#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
PlayerX 内置 FFmpeg 静态库构建脚本
（从原 build/build_tools.py 中"FFmpeg 部分"提取并精简，剔除 SDL/SDL_ttf/video-compare）

用法（一般由 build_deps.py 自动调起，也支持单独调用）：
    python3 scripts/build_ffmpeg.py -p macos
    python3 scripts/build_ffmpeg.py -p windows

源码：
    PlayerX/third_party/ffmpeg     ← FFmpeg submodule
产物：
    PlayerX/third_party/ffmpeg/build/<obj|install>          (macOS)
    PlayerX/third_party/ffmpeg/build/<obj_win|install_win>  (Windows 交叉)
"""

import argparse
import datetime
import os
import shutil
import subprocess
import sys


# ─── 颜色输出 ──────────────────────────────────────────────────────────────────
def _c(code, msg):
    return f"\033[{code}m{msg}\033[0m" if sys.stdout.isatty() else msg


def info(msg):    print(_c("34", f"[FFMPEG]  {msg}"))
def success(msg): print(_c("32", f"[FFMPEG]  {msg}"))
def warn(msg):    print(_c("33", f"[FFMPEG]  {msg}"))
def error(msg):   print(_c("31", f"[FFMPEG]  {msg}"), file=sys.stderr)


def run(cmd, cwd=None, log_file=None, env=None):
    """运行命令，可选地把过程记录到 log_file。失败直接 sys.exit(1)。"""
    info("$ " + (" ".join(cmd) if isinstance(cmd, list) else cmd))

    if log_file:
        with open(log_file, "a", encoding="utf-8") as f:
            f.write(f"=== {datetime.datetime.now():%Y%m%d %H:%M:%S} ===\n")
            f.write(f"Command: {' '.join(cmd) if isinstance(cmd, list) else cmd}\n")
            f.write(f"Working directory: {cwd or os.getcwd()}\n")
            f.write("-" * 80 + "\n")

    result = subprocess.run(
        cmd, cwd=cwd, capture_output=bool(log_file),
        text=True, encoding="utf-8", errors="replace", env=env,
    )

    if log_file and result.stdout is not None:
        with open(log_file, "a", encoding="utf-8") as f:
            if result.stdout:
                f.write("STDOUT:\n" + result.stdout + "\n")
            if result.stderr:
                f.write("STDERR:\n" + result.stderr + "\n")
            f.write("=" * 80 + "\n\n")

    if result.returncode != 0:
        error(f"命令执行失败: {' '.join(cmd) if isinstance(cmd, list) else cmd}")
        if result.stderr:
            error(f"错误输出:\n{result.stderr}")
        if log_file:
            error(f"详细日志: {log_file}")
        sys.exit(1)
    return result


# ─── 路径配置 ──────────────────────────────────────────────────────────────────
SCRIPT_DIR   = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)                       # PlayerX/
FFMPEG_SRC   = os.path.join(PROJECT_ROOT, "third_party", "ffmpeg")
# 产物放在项目顶层 build/third_party/ffmpeg/ 下，避免污染 submodule 源码目录
FFMPEG_BUILD = os.path.join(PROJECT_ROOT, "build", "third_party", "ffmpeg")


def dirs_for(platform_name: str):
    """根据目标平台返回 (build_dir, install_dir)。"""
    suffix = "_win" if platform_name == "windows" else ""
    build_dir   = os.path.join(FFMPEG_BUILD, f"obj{suffix}")
    install_dir = os.path.join(FFMPEG_BUILD, f"install{suffix}")
    return build_dir, install_dir


# ─── 子模块自检 ────────────────────────────────────────────────────────────────
def ensure_submodule_ready():
    """如果 third_party/ffmpeg 是空目录，提醒用户先 init submodule。"""
    if not os.path.isdir(FFMPEG_SRC) or not os.path.isfile(os.path.join(FFMPEG_SRC, "configure")):
        error(f"未找到 FFmpeg 源码：{FFMPEG_SRC}")
        error("请先初始化子模块：")
        error("  git submodule update --init --recursive")
        sys.exit(1)


# ─── FFmpeg 编译 ──────────────────────────────────────────────────────────────
def build_ffmpeg(target: str, mode: str, log_file: str):
    """调用 FFmpeg 自带 configure 进行编译。

    target : "macos" | "windows"
    mode   : "static" | "shared" | "both"
    """
    build_dir, install_dir = dirs_for(target)

    configure = os.path.join(FFMPEG_SRC, "configure")
    cfg_args = [configure, f"--prefix={install_dir}"]

    # PlayerX: 新版 FFmpeg（>= 8.1）会自动探测 Homebrew 的 libcurl 并启用
    # libcurl 协议，PlayerX 自带网络层且 CMake 未链接 curl，会导致符号缺失。
    # 显式禁用，保持与旧版 8.0.x 的行为一致。
    cfg_args += ["--disable-libcurl"]

    if mode == "shared":
        cfg_args += ["--enable-shared", "--disable-static"]
    elif mode == "static":
        cfg_args += ["--disable-shared", "--enable-static"]
    else:
        cfg_args += ["--enable-shared", "--enable-static"]

    if target == "macos":
        # 与 PlayerX 的最低系统版本对齐（见 build.py 的 MACOS_MIN_FALLBACK，
        # macOS 13 是 legacy 通道包的目标）。
        # 不显式指定时，FFmpeg 会采用构建机 SDK 的默认部署目标（本机 macOS 26 →
        # minos 26.0），链接进 13.0 的主程序会产生
        #   "object file was built for newer macOS version (26.0) than being linked (13.0)"
        # 并存在引用老系统上不存在的符号、运行期崩溃的风险。
        cfg_args += [
            "--extra-cflags=-mmacosx-version-min=13.0",
            "--extra-ldflags=-mmacosx-version-min=13.0",
        ]

    if target == "windows":
        cfg_args += [
            "--enable-cross-compile",
            "--target-os=mingw32",
            "--arch=x86_64",
            "--cross-prefix=x86_64-w64-mingw32-",
            # configure 默认找 ${cross_prefix}pkg-config（mingw 专用），
            # 本机不存在会退化为 false，导致 libdav1d 检测必挂；
            # 显式用宿主 pkg-config（.pc 里写的是交叉库绝对路径）。
            "--pkg-config=pkg-config",
            # 避免链接 video-compare/PlayerX 时的额外 Win32 系统库依赖
            "--disable-mediafoundation",
            "--enable-schannel",
            "--enable-protocol=tls",
            "--enable-protocol=https",
            "--disable-dxva2",
            "--disable-d3d11va",
            "--disable-indev=dshow",
            "--disable-outdev=sdl",
        ]
        if mode == "static":
            cfg_args += [
                "--pkg-config-flags=--static",
                "--extra-ldflags=-static -static-libgcc -static-libstdc++",
            ]
        # Windows：启用 libdav1d（AV1 软件解码）。
        # Windows 构建禁用了 d3d11va/dxva2/mediafoundation 三条硬解路径，
        # 内置 av1dec 仅有 hwaccel 包装，无 dav1d 时 AV1 完全无法出画面
        # （表现为黑屏 + 刷屏 "Your platform doesn't support hardware
        #   accelerated AV1 decoding"）。
        # 静态库来自 macOS 上 mingw-w64 交叉编译（build-static-win），
        # 随 ffmpeg 静态链接，不引入 DLL 依赖。
        dav1d_win_lib = os.path.join(PROJECT_ROOT, "build", "deps", "dav1d",
                                     "build-static-win", "src", "libdav1d.a")
        dav1d_win_pc = os.path.join(PROJECT_ROOT, "build", "deps", "dav1d",
                                    "pkgconfig-win")
        if os.path.isfile(dav1d_win_lib) and os.path.isfile(os.path.join(dav1d_win_pc, "dav1d.pc")):
            cfg_args += ["--enable-libdav1d"]
        else:
            warn("未找到 build/deps/dav1d Windows 静态库，跳过 --enable-libdav1d（AV1 无法软解）")
            warn("构建方法：build/deps/dav1d 源码目录内执行")
            warn("  meson setup build-static-win --cross-file meson-cross-win64.txt "
                 "--default-library=static --buildtype=release "
                 "-Denable_tools=false -Denable_tests=false && ninja -C build-static-win")
    else:
        # macOS：启用 libdav1d（AV1 软件解码）。
        # Apple Silicon（M1~M3）VideoToolbox 不支持 AV1 硬解，内置 av1dec
        # 仅有 hwaccel 包装，无 dav1d 时 AV1 完全无法出画面。
        # 静态库来自 build/deps/dav1d（源码 1.5.1，meson build-static 产物），
        # 静态链接进 ffmpeg，不引入 brew 动态库依赖。
        # pkg-config 路径在下方 run(cfg_args, env=...) 里经 PKG_CONFIG_PATH 传入。
        dav1d_root = os.path.join(PROJECT_ROOT, "build", "deps", "dav1d")
        dav1d_build = os.path.join(dav1d_root, "build-static")
        if os.path.isfile(os.path.join(dav1d_build, "src", "libdav1d.a")):
            cfg_args += ["--enable-libdav1d"]
        else:
            warn("未找到 build/deps/dav1d 静态库，跳过 --enable-libdav1d（AV1 无法软解）")
            warn("构建方法：build/deps/dav1d 源码目录内执行")
            warn("  meson setup build-static --default-library=static "
                 "--buildtype=release -Denable_tools=false -Denable_tests=false && ninja -C build-static")

    # 执行 configure + make + make install
    run_env = None
    # 各平台 dav1d 静态库的 pkg-config 目录（存在才注入 PKG_CONFIG_PATH）：
    #   macOS    → build-static/meson-private（meson 生成，mac 交叉不需要）
    #   Windows  → pkgconfig-win（手写 .pc，meson 生成的 prefix 指向宿主不可用）
    dav1d_dep = os.path.join(PROJECT_ROOT, "build", "deps", "dav1d")
    pkg_candidates = {
        "macos": os.path.join(dav1d_dep, "build-static", "meson-private"),
        "windows": os.path.join(dav1d_dep, "pkgconfig-win"),
    }
    pkg_dir = pkg_candidates.get(target)
    if pkg_dir and os.path.isfile(os.path.join(pkg_dir, "dav1d.pc")):
        run_env = dict(os.environ)
        existing = run_env.get("PKG_CONFIG_PATH", "")
        run_env["PKG_CONFIG_PATH"] = (pkg_dir + (os.pathsep + existing
                                                 if existing else ""))

    run(cfg_args, cwd=build_dir, log_file=log_file, env=run_env)
    run(["make", "-j", str(os.cpu_count() or 1)], cwd=build_dir, log_file=log_file)
    run(["make", "install"], cwd=build_dir, log_file=log_file)


def init_dirs(build_dir: str, install_dir: str, clean: bool):
    if clean:
        for d in (build_dir, install_dir):
            if os.path.isdir(d):
                shutil.rmtree(d)
    os.makedirs(build_dir, exist_ok=True)
    os.makedirs(install_dir, exist_ok=True)


def main():
    parser = argparse.ArgumentParser(description="PlayerX 内置 FFmpeg 构建脚本")
    parser.add_argument("-p", "--platform", required=True, choices=["macos", "windows"],
                        help="目标平台")
    parser.add_argument("-m", "--mode", default="static", choices=["static", "shared", "both"],
                        help="链接模式（PlayerX 默认 static）")
    parser.add_argument("--clean", action="store_true",
                        help="构建前清理 build/install 目录")
    parser.add_argument("--skip-if-exists", action="store_true",
                        help="如果 install 已存在 libavformat.a/libavformat.lib 则直接跳过")
    args = parser.parse_args()

    ensure_submodule_ready()

    build_dir, install_dir = dirs_for(args.platform)

    # 探测是否已有可用产物（避免每次重编）
    if args.skip_if_exists:
        lib_dir = os.path.join(install_dir, "lib")
        for name in ("libavformat.a", "avformat.lib"):
            if os.path.isfile(os.path.join(lib_dir, name)):
                success(f"已存在 FFmpeg 安装：{install_dir}（跳过编译）")
                return

    init_dirs(build_dir, install_dir, args.clean)

    log_filename = f"build_ffmpeg_{datetime.datetime.now():%Y%m%d_%H%M%S}.log"
    log_file = os.path.join(build_dir, log_filename)

    info(f"开始构建 FFmpeg ({args.platform}, {args.mode})")
    info(f"  源码:     {FFMPEG_SRC}")
    info(f"  构建目录: {build_dir}")
    info(f"  安装目录: {install_dir}")
    info(f"  日志文件: {log_file}")

    build_ffmpeg(args.platform, args.mode, log_file)

    success(f"FFmpeg 构建完成：{install_dir}")


if __name__ == "__main__":
    main()
