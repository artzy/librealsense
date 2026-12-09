#include "replas3d/kinfu/kinfu.hpp"
#include "rs3d/rfs.h"

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <ctime>
#include <iostream>
#include <string>
#include <vector>

static float max_dist = 1.10f;

static void printUsage() {
    std::cout
        << "rs-kinfu --sequence PATH.rf3|.rfs [--out mesh.ply] [--frames N]\n"
        << "         [--depth-min M] [--depth-max M] [--reset-after N]\n"
        << "Offline RGB-D from RS3 .rf3 (or ImFusion .rfs). No live camera.\n"
        << "--reset-after 0 (default) keeps the TSDF on ICP loss; N>0 resets after N fails.\n";
}

static std::string defaultPlyName() {
    char fname[64];
    const std::time_t t = std::time(nullptr);
    std::tm now{};
#if defined(_WIN32)
    localtime_s(&now, &t);
#else
    localtime_r(&t, &now);
#endif
    std::strftime(fname, sizeof(fname), "kinfu_%Y%m%d_%H%M%S.ply", &now);
    return fname;
}

static void depthMmToU16(const float* mm, int sw, int sh, int stride, float dmin_m, float dmax_m,
                         std::vector<std::uint16_t>& out, int& ow, int& oh) {
    ow = sw / stride;
    oh = sh / stride;
    out.assign(static_cast<size_t>(ow) * oh, 0);
    const float min_mm = dmin_m * 1000.f;
    const float max_mm = dmax_m * 1000.f;
    for (int y = 0; y < oh; ++y) {
        for (int x = 0; x < ow; ++x) {
            float best = 0.f;
            for (int dy = 0; dy < stride; ++dy) {
                for (int dx = 0; dx < stride; ++dx) {
                    const float v = mm[(y * stride + dy) * sw + (x * stride + dx)];
                    if (v < min_mm || v > max_mm) {
                        continue;
                    }
                    if (best <= 0.f || v < best) {
                        best = v;
                    }
                }
            }
            if (best > 0.f) {
                const int u = static_cast<int>(best + 0.5f);
                out[static_cast<size_t>(y) * ow + x] =
                    static_cast<std::uint16_t>(std::min(u, 65535));
            }
        }
    }
}

static int runSequence(const std::string& path, const std::string& out_ply, int max_frames,
                       float dmin, float dmax, int reset_after) {
    rs3d::RfsPlayback pb;
    if (!pb.open(path.c_str())) {
        std::cerr << "Failed to open sequence: " << path << '\n';
        return 2;
    }
    const int total = pb.frameCount();
    const int use = (max_frames > 0 && max_frames < total) ? max_frames : total;
    const int dw = pb.depthWidth();
    const int dh = pb.depthHeight();
    const int cw = pb.colorWidth();
    const int ch = pb.colorHeight();
    const rs3d::Mat3 Kd = pb.depthIntrinsics();
    const int stride = (dw >= 960) ? 2 : 1;
    int w = 0, h = 0;
    std::vector<std::uint16_t> depth_u16;
    const float sx = 1.f / static_cast<float>(stride);
    const float sy = 1.f / static_cast<float>(stride);

    std::cout << "sequence: " << path << '\n'
              << "container=" << (pb.isRecFusionContainer() ? "ImFusion.rfs" : "RS3D.rf3")
              << " frames=" << total << " using=" << use << '\n'
              << "depth=" << dw << 'x' << dh << " color=" << cw << 'x' << ch
              << " stride=" << stride << '\n'
              << "depthK fx=" << Kd(0, 0) << " fy=" << Kd(1, 1)
              << " cx=" << Kd(0, 2) << " cy=" << Kd(1, 2) << '\n';

    replas3d::kinfu::Params params = replas3d::kinfu::Params::defaultParams();
    params.frame_width = dw / stride;
    params.frame_height = dh / stride;
    params.fx = static_cast<float>(Kd(0, 0)) * sx;
    params.fy = static_cast<float>(Kd(1, 1)) * sy;
    params.cx = static_cast<float>(Kd(0, 2)) * sx;
    params.cy = static_cast<float>(Kd(1, 2)) * sy;
    params.depth_factor = 1000.f;
    params.icp_dist_thresh = 0.2f;
    params.icp_angle_thresh = 60.f * 3.14159265f / 180.f;
    params.volume_dims = 256;
    params.tsdf_trunc_dist = 7.f * params.voxelSize();

    std::cout << "KinFu: Replas3D CPU TSDF+ICP from RF3 (no live camera, no RecFusion)\n"
              << "reset_after=" << reset_after
              << (reset_after <= 0 ? " (disabled: skip lost frames, keep volume)\n"
                                   : " consecutive ICP fails\n");
    replas3d::kinfu::KinFu kf(params);

    rs3d::DepthImage depth(dw, dh);
    rs3d::ColorImage color(cw, ch, 3);
    int ok = 0;
    int fail = 0;
    int reset_n = 0;
    int fail_streak = 0;

    for (int i = 0; i < use; ++i) {
        if (!pb.readImage(i, depth, color)) {
            std::cerr << "readImage failed at " << i << '\n';
            ++fail;
            continue;
        }
        depthMmToU16(depth.data(), dw, dh, stride, dmin, dmax, depth_u16, w, h);
        if (w != params.frame_width || h != params.frame_height) {
            std::cerr << "unexpected size " << w << 'x' << h << '\n';
            return 3;
        }
        if (!kf.update(depth_u16.data(), w, h)) {
            ++fail;
            ++fail_streak;
            if (reset_after > 0 && fail_streak >= reset_after) {
                kf.reset();
                fail_streak = 0;
                ++reset_n;
                std::cout << "reset at frame " << i << '\n';
            }
        } else {
            ++ok;
            fail_streak = 0;
        }
        if ((i + 1) % 10 == 0 || i + 1 == use) {
            std::cout << "frame " << (i + 1) << "/" << use << " tracked=" << ok
                      << " fail=" << fail << " reset=" << reset_n << '\n';
        }
    }
    pb.close();

    const std::string ply = out_ply.empty() ? defaultPlyName() : out_ply;
    if (kf.saveCloudPlyMm(ply, dmin, dmax)) {
        std::cout << "saved " << ply << '\n';
        return 0;
    }
    std::cerr << "PLY save skipped (empty cloud)\n";
    return 4;
}

int main(int argc, char** argv) {
    std::string sequence;
    std::string out_ply;
    int max_frames = 0;
    int reset_after = 0;
    float dmin = 0.75f;
    float dmax = 1.10f;
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--sequence" && i + 1 < argc) {
            sequence = argv[++i];
        } else if (a == "--out" && i + 1 < argc) {
            out_ply = argv[++i];
        } else if (a == "--frames" && i + 1 < argc) {
            max_frames = std::atoi(argv[++i]);
        } else if (a == "--depth-min" && i + 1 < argc) {
            dmin = std::strtof(argv[++i], nullptr);
        } else if (a == "--depth-max" && i + 1 < argc) {
            dmax = std::strtof(argv[++i], nullptr);
        } else if (a == "--reset-after" && i + 1 < argc) {
            reset_after = std::atoi(argv[++i]);
        } else if (a == "-h" || a == "--help") {
            printUsage();
            return 0;
        } else {
            std::cerr << "Unknown arg: " << a << '\n';
            printUsage();
            return 1;
        }
    }
    if (sequence.empty()) {
        std::cerr << "Live camera disabled. Pass --sequence PATH.rf3\n";
        printUsage();
        return 1;
    }
    max_dist = dmax;
    return runSequence(sequence, out_ply, max_frames, dmin, dmax, reset_after);
}
