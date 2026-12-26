# AL-smartctl — Android native smartctl (x86_64 / ARM64)

两个独立的 Android ELF 可执行文件（API 26 / Android 8.0+）：

| 文件 | ABI | Target |
|---|---|---|
| `dist/smartctl-aarch64-linux-android` | arm64-v8a | `aarch64-linux-android.26` |
| `dist/smartctl-x86_64-linux-android` | x86_64 | `x86_64-linux-android.26` |

```sh
# 在设备上（root / 有 /dev 访问权限时）
adb push dist/smartctl-aarch64-linux-android /data/local/tmp/smartctl
adb shell "chmod 755 /data/local/tmp/smartctl && /data/local/tmp/smartctl --version"
```

> 编译成功 ≠ SMART 功能在每台设备上可用。能否读取 ATA/NVMe SMART
> 取决于三件事：① 编译支持（本仓库已包含，见下）、② 内核驱动
> （`sd`/`nvme`/`sg` 驱动、`SG_IO` / `NVME_IOCTL_ADMIN_CMD` 等 ioctl），
> ③ 权限（通常需要 root 或对 `/dev/sd*`、`/dev/nvme*` 的读权限）。
> 在沙箱里没有 Android 设备与真机验证，`--version`/`--scan` 之外的
> 真机结果需要你在设备上确认。

## 包含的功能

- smartmontools **7.5** 全部 `smartctl` 源文件（`smartctl_SOURCES` +
  Linux `os_deps`：`os_linux.o cciss.o dev_areca.o`），**只构建
  `smartctl`，不构建 `smartd`**。
- `--version`、`--scan`、`--scan-open`、`-i`、`-a` 等全部命令行选项
  （源码未裁剪，NVMe devicescan 已启用：`WITH_NVME_DEVICESCAN`）。
- ATA SMART（`SG_IO` v3/v4、legacy HDIO 路径保留）、SATA 健康状态、
  NVMe SMART（`NVME_IOCTL_ADMIN_CMD`，通过内置 `linux_nvme_ioctl.h`）、
  自检 `-t short/long` 等。
- 内置 drivedb（`drivedb.h`，未定义 `SMARTMONTOOLS_DRIVEDBDIR`），
  因此二进制不依赖任何外部数据文件；`/etc/smart_drivedb.h` 仅在存在时读取。

## 链接与“静态”说明

- 动态链接 Android **Bionic** `libc.so` / `libdl.so`（设备系统自带，
  `DT_NEEDED` 只有这两项），解释器 `/system/bin/linker64`。
- **libc++（C++ 标准库）与 compiler-rt 静态链接进二进制**，不需要
  `libstdc++.so` / `libclang_rt` 等运行时库。Bionic 本身不提供静态
  libc（`libc.a` 仅供静态链接的特殊用途），因此完全静态链接在
  Android 上不现实：官方 NDK 也是动态链接 `libc.so`。这是 Android
  平台限制，不是本构建的缺失。
- 不依赖 Termux，不修改设备系统文件，不需要额外安装任何库。

## 工具链来源（重要）

构建环境（本沙箱）的外网只放行 `github.com` / `codeload.github.com` /
`api.github.com` / `pypi.org` / `registry.npmjs.org` 等：

- `dl.google.com`（官方 Android NDK 唯一分发地址）**不可达**；
- GitHub Release 资源站 `release-assets.githubusercontent.com` **不可达**，
  因此任何以 Release Asset 形式分发的 NDK 镜像都下载不到；
- 系统没有 Autotools（`apt` 同样不可达），官方 `autogen.sh` 无法运行。

为此，本仓库采用**可复现的等价工具链**，全部组件来自官方源：

| 组件 | 来源 |
|---|---|
| smartmontools 7.5 | `github.com/smartmontools/smartmontools` 标签 `RELEASE_7_5`（codeload，SHA-256 已校验） |
| Bionic 头文件 / CRT / 符号表 | AOSP `github.com/android/platform_bionic`，固定在 `61b82c36e6a95537bf8d3e509c3b21db5c30fa8b`（2024-07-16，即 NDK r27 发布日） |
| C/C++ 编译器 | Zig **0.17.1**（LLVM/Clang 前端，PyPI `ziglang` wheel） |

`scripts/build-sysroot.sh` 从 Bionic 源码现场生成一个 NDK sysroot 的
等价物：头文件（`libc/include` + 内核 UAPI）、CRT 对象（`crtbegin.c`
即 Bionic 的 `_start`，`crtend`/`crt_pad_segment`，`crtbrand` 写入
API 26 的 `.note.android.ident`）、以及由 `libc/libm/libdl.map.txt`
生成的**链接期 stub `.so`**（与 NDK sysroot 的 stub 机制相同：不含
实现代码，运行期由设备真实 `libc.so` 解析）。`scripts/gen-config.py`
复现了官方 `configure` 在 Linux/Android 上的检测结果
（`HAVE_CLOSE_RANGE` 因 API 34 才引入而未定义等，逐项在脚本注释中说明）。

如果你的机器上有官方 Android NDK，smartmontools 源码与 `config.h`
可直接用 NDK clang 构建（同一批源文件）；但在本沙箱里上述做法
无法获得 NDK，因此交付的二进制由本仓库脚本构建并验证。

## Android 适配补丁

只有一个补丁：`patches/android-glob-pre28.patch`

Bionic 在 **API 28** 才引入 `glob()`/`globfree()`，而目标是 API 26。
补丁把 `os_linux.cpp` 的 `get_dev_list()` 改为在
`__ANDROID_API__ < 28` 时用 `opendir/readdir + fnmatch` 枚举设备目录，
API ≥ 28 仍用原 `glob`。补丁只作用在构建时的源码副本上，上游源码
保持原样。

## 复现构建

```sh
sh scripts/fetch-sources.sh work/downloads
export SMARTMONTOOLS_SRC=work/downloads/smartmontools-RELEASE_7_5/smartmontools
export BIONIC_SRC=work/downloads/platform_bionic
export ZIG=work/downloads/ziglang/zig

sh scripts/build-smartctl.sh aarch64-linux-android 26
sh scripts/build-smartctl.sh x86_64-linux-android 26
sh scripts/verify.sh dist "$BIONIC_SRC"   # 无设备 ELF 验证
```

脚本不读取、不写入任何代理环境变量。`work/` 是可删除的构建缓存。

## 验证结果

`scripts/verify.sh` 对两个二进制全部通过：

- ELF64 / AArch64 或 X86-64，PIE，解释器 `/system/bin/linker64`；
- `DT_NEEDED` 仅 `libc.so`、`libdl.so`（libc++ 静态链接）；
- `.note.android.ident` API 26（`0x1a`）；LOAD 段 ≥ 16 KiB 对齐
  （Android 15+ 大页兼容）；
- 103 个未定义符号全部属于 API 26 Bionic 符号集（无 glibc 专有符号）；
- 无 `glibc` / 代理相关字符串。

宿主机冒烟测试：`sh scripts/build-smartctl.sh --host /tmp/hostbuild`
用系统 g++ 构建并运行 `--version` / `--scan` 通过（仅验证
`config.h` 模板逻辑）。

## 已知限制

- 未在真机上验证 `SG_IO` / NVMe ioctl：不同 Android 内核可能未启用
  `CONFIG_SCSI_SG_V4`、`CONFIG_BLK_DEV_NVME` 等，或 SELinux 拒绝访问。
  `--scan` 在无设备时返回空列表是正常现象。
- `/dev/sd*`、`/dev/nvme*` 的访问通常需要 root（`su`）或 AppOps 授权；
  非 root 用户下 `-i`/`-a` 多数会报 `Permission denied`，这是设备权限
  问题，与二进制无关。
- `smartd` 守护进程未构建（任务要求为单文件 `smartctl`）。
- 构建日期横幅使用 `__DATE__`（上游 `svnversion.h` 在 tarball 检出中
  无修订信息时才会出现），不影响功能。
