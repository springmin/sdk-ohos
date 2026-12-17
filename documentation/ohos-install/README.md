# .NET for OpenHarmony — 安装指南
> 诊断码说明：[docs/ohos-diagnostics.md](../../docs/ohos-diagnostics.md)。
>
> **Release tag convention (11.0.2+):** new releases use `v<version>-openharmony`
> (for example `v11.0.2-openharmony`). The `-ohos` tags in the historical table below are RC/11.0.0 assets
> and are not used for new releases.


在 OpenHarmony 设备上安装 .NET SDK / Runtime（含 ASP.NET Core），自动完成
OpenHarmony 特有的代码签名。

**适用于**：2026-08-26 及之后构建的产物（SDK 内嵌全部 OpenHarmony 修复 + ASP.NET Core runtime）。

---

## 当前 11.0.1 发布

| 仓库 | Release | 内容 |
|---|---|---|
| `sdk-ohos` | `v11.0.101-openharmony-r3` | SDK 11.0.101（OpenSSL 3.6.5，已含 ASP.NET Core runtime） |
| `runtime-ohos` | `v11.0.1-openharmony` | Runtime 11.0.1（OpenSSL 3.6.5） |
| `ohos-workload` | `workload-1.0.7` | OpenHarmony workload 1.0.7（Sdk pack 1.0.4，runtime/aspnetcore 11.0.1） |

`install-dotnet-ohos.sh sdk` 会从 `versions.env` 解析 `v11.0.101-openharmony-r3`；
初始的 `v11.0.101-openharmony` tarball 已被 r3 取代（其 shared runtime 为
OpenSSL 3.3.1），不要再用它做 11.0.1 安装。11.0.2 使用 workload `1.0.8`。

### 安装 11.0.1

```sh
sh eng/ohos-install/install-dotnet-ohos.sh sdk
sh eng/ohos-install/install-dotnet-ohos.sh runtime   # 可选：单独更新 runtime
```

安装后校验：

```sh
dotnet --version                                      # 11.0.101
dotnet workload list                                  # openharmony 1.0.7
strings "$DOTNET_ROOT/shared/Microsoft.NETCore.App/11.0.1/\
libSystem.Security.Cryptography.Native.OpenSsl.so" | grep "OpenSSL 3.6.5"
```

---

## 1. 下载产物（GitHub Release）

三个仓库的 Release 提供交叉编译好的 `openharmony-arm64` 产物：

> 版本 pin 统一在 `eng/ohos-install/versions.env`（下表为当前默认值）。
>
> 维护者：锚点更新时运行 `sh eng/ohos-install/refresh-release-anchors.sh`，脚本会拉取
> Release 的 `SHA256SUMS` 并列出 `SDK_TARBALL_SHA256` / `RUNTIME_TARBALL_SHA256` /
> `SELFSIGN_SHA256` 的候选值与当前 pin。
> SDK release 必须包含 `dotnet-sdk-*.tar.gz`：stage 4 打包（`pack-sdk.sh`）未产出该
> tarball 时构建显式失败（fail-closed），不会静默发布缺 SDK 的 release。

| 仓库 | Release | 内容 | 下载 |
|---|---|---|---|
| [springmin/sdk-ohos](https://github.com/springmin/sdk-ohos/releases) | `v11.0.100-rc.2.26451.112-openharmony` | **SDK**（含 ASP.NET Core runtime + 全部修复，175MB） | `dotnet-sdk-11.0.100-rc.2.26451.112-openharmony-arm64.tar.gz` |
| [springmin/runtime-ohos](https://github.com/springmin/runtime-ohos/releases) | `v11.0.0-rc.2.26451.112-openharmony` | **Runtime**（仅运行，15MB） | `dotnet-runtime-11.0.0-rc.2.26451.112-openharmony-arm64.tar.gz` |
| [springmin/aspnetcore-ohos](https://github.com/springmin/aspnetcore-ohos/releases) | `v11.0.0-rc.2.26451.112-ohos`（历史资产） | **ASP.NET Core**（单独分发用，19MB） | `aspnetcore-runtime-11.0.0-rc.2.26451.112-openharmony-arm64.tar.gz` |

> **推荐**：直接安装 **SDK** 即可——它已内嵌 ASP.NET Core runtime，
> 一个包同时满足编译与运行（含 web 应用）。Runtime 包仅用于只想运行 .NET
> 应用的场景。

> ⚠️ **重要**：文件下载后请移动到当前用户可读的目录（如 `Download/`）。
> 若文件位于其他应用沙箱内（如微信收到的文件），OpenHarmony 会拒绝读取。

> **下载提速 / 核验约定**：直连 GitHub 慢或抖动时，可在原 URL 前加镜像前缀
> `https://gh-proxy.com/`（快通道；安装器与 CI 已内置镜像回退）。核验请用
> **API / `gh release download`**（同一 URL 的裸 `curl` 可能命中 CDN 旧缓存；
> 且 proxy 按**原 URL** 缓存，加查询串无法击穿缓存）。资产大小/摘要以 release
> 的 `SHA256SUMS` 与 `.sha256` sidecar 为准。

## 2. 安装

### 方式 A：一键脚本（推荐）

```sh
# 1. 下载脚本到设备（任意可写目录）
#    从 sdk-ohos 仓库获取，或本地已有

# 2. 安装最新 SDK（含 ASP.NET Core）
sh eng/ohos-install/install-dotnet-ohos.sh sdk

# 3. 或安装最新 Runtime
sh eng/ohos-install/install-dotnet-ohos.sh runtime

# 4. 或用本地文件 / 自定义 URL
sh eng/ohos-install/install-dotnet-ohos.sh ~/Download/dotnet-sdk-11.0.100-rc.2.26451.112-openharmony-arm64.tar.gz
sh eng/ohos-install/install-dotnet-ohos.sh https://github.com/springmin/sdk-ohos/releases/download/v11.0.100-rc.2.26451.112-openharmony/dotnet-sdk-11.0.100-rc.2.26451.112-openharmony-arm64.tar.gz

# 5. 自定义安装目录
INSTALL_DIR=/data/xxx/dotnet sh eng/ohos-install/install-dotnet-ohos.sh sdk
```

### 方式 B：versions.env 薄封装（共享 dotnet-install.sh）

`eng/ohos-install/install-dotnet-from-pins.sh` 读取同一份
`eng/ohos-install/versions.env`，把下载、摘要校验、解压、ELF 签名和（可选）workload
交给 `eng/ohos-install/vendor/dotnet-install.sh`（来自
`springmin/install-scripts-ohos`，见 `vendor/README.md`）。本仓只保留后置步骤：
C++ 运行时、`libhostpolicy`、profile 写入。

```sh
sh eng/ohos-install/install-dotnet-from-pins.sh sdk
sh eng/ohos-install/install-dotnet-from-pins.sh runtime

# 本地文件 / 镜像 / 关闭签名（验证用）
SDK_TARBALL_URL=file:///data/.../dotnet-sdk-11.0.100-openharmony-arm64.tar.gz \
INSTALL_DIR=/data/xxx/dotnet SIGN_MODE=none \
  sh eng/ohos-install/install-dotnet-from-pins.sh sdk

# 用另一份 pin 文件
OHOS_VERSIONS_ENV=~/versions-nosha.env sh eng/ohos-install/install-dotnet-from-pins.sh sdk
```

无 `SDK_TARBALL_SHA256` 时**拒绝安装**（`ALLOW_UNVERIFIED=1` 仅限本地实验）。
workload 不做自动 release 解析；需要时传 `WORKLOAD_BUNDLE=<path|url>`，或继续用
方式 A。

脚本自动完成：
1. 从 GitHub Release 下载（或使用本地 tar.gz）
2. 解压到 `$HOME/.dotnet`（默认）
3. 部署 **C++ 运行时库**（`libstdc++.so.6` + `libgcc_s.so.1`，从 ILCompiler pack 提取到 `/lib` 或 `$INSTALL_DIR/lib`）——设备端 NativeAOT（`ilc`）必需
4. 为所有 ELF 二进制添加 `.codesign` 签名段
5. 写入 `DOTNET_ROOT` + `PATH` 到 `~/.bashrc` / `~/.zshrc` / `~/.profile`（已存在则跳过）
6. `dotnet --list-runtimes` 验证

> **摘要锚定（`eng/ohos-install/versions.env`）**：SDK / Runtime / selfsign /
> workload bundle 各有外部锚（`SDK_TARBALL_SHA256`、`RUNTIME_TARBALL_SHA256`、
> `SELFSIGN_SHA256`、`WORKLOAD_BUNDLE_SHA256`）。下载后先用锚校验，**不符即拒绝**
> （不再回退同 release 的 `SHA256SUMS`/API digest；后者仅作为未命中锚时的次级
> 证据）。`WORKLOAD_BUNDLE_VERSION` + `WORKLOAD_BUNDLE_SHA256` 随**每次 workload
> bundle 重打包**一起更新；未命中锚的 bundle（版本变化等）回退既有语义。
> `WORKLOAD_SHA256=<hex>` 可显式覆盖 bundle 锚（用于更新的包；与锚不符时会告警），
> `ALLOW_UNVERIFIED=1` 才完全跳过校验（不安全，仅离线/遗留场景）。

> **设备端 NativeAOT 说明**：HarmonyOS 只带 LLVM `libc++_shared.so`，而 ilc（AOT 编译器）
> 链接 GNU `libstdc++.so.6` + `libgcc_s.so.1`。安装脚本会自动部署这两个库
> （ILCompiler pack 已携带）。若部署到 `$INSTALL_DIR/lib`（`/lib` 不可写时），
> 运行 ilc 需 `LD_LIBRARY_PATH=$INSTALL_DIR/lib`。
>
> **NativeAOT 发布（实验）**：`dotnet publish -r openharmony-arm64 -p:PublishAot=true`
> 的完整流程、RID → pack 解析映射、离线 pack 获取（release `aot-packs-*` +
> `fetch-nativeaot-packs.sh`）与已知限制见 **[NATIVE-AOT.md](NATIVE-AOT.md)**。

### 方式 B：手动安装

```sh
export DOTNET_ROOT=$HOME/.dotnet
mkdir -p "$DOTNET_ROOT"
tar zxf dotnet-sdk-11.0.100-rc.2.26451.112-openharmony-arm64.tar.gz -C "$DOTNET_ROOT"
# 签名（见 §3）
export PATH=$PATH:$DOTNET_ROOT:$DOTNET_ROOT/tools
dotnet --list-runtimes
```

## 3. 代码签名（OpenHarmony 特有）

OpenHarmony 只执行带 `.codesign` 段的 ELF。**Release 产物未预签名**，
解压后必须签名（`execve` 未签名 → `EACCES`）。

> 签名分两层：SDK 负责 build/publish 产物的本地执行签名（`.codesign`，覆盖
> `dotnet run file.cs` / portable，对应 macOS 的 `codesign --sign -`）；HAP 载荷和
> HAP 包的分发签名由 OpenHarmony workload 的 HAP targets 负责。两层都需要，不能互相替代。
>
> 构建/发布时的签名错误码（NETSDK1248–NETSDK1251）见
> [SIGNING-ERRORS.md](SIGNING-ERRORS.md)。

脚本按顺序使用签名工具（**selfsign 优先**）：
1. `selfsign`（C# AOT 单文件签名工具，见下方）——脚本自动从
   sdk-ohos Release 下载设备端预构建版并部署到 `$INSTALL_DIR/selfsign`
   （与 `dotnet`/`dnx` 平行，`$INSTALL_DIR` 已在 PATH 上，开箱即用）；
   若本机已存在（PATH 上或已部署）则直接使用
2. `binary-sign-tool`（OHOS SDK / harmonybrew，自动探测）——仅当
   selfsign 不可用（下载失败 / 离线安装 / 未预签名且无法自举）时回退

> `binary-sign-tool` 来自用户自装的 OHOS SDK/harmonybrew，仓库无法为它锚定
> 唯一摘要；设置 `BINARY_SIGN_TOOL_SHA256=<hex>` 后，脚本会在执行前校验该
> 文件，摘要不符即拒绝安装；未设置时按"未 pin"告警后回退使用（selfsign
> 仍为首选）。

> 自动部署的 selfsign 若未携带 `.codesign`，脚本会用 binary-sign-tool
> 为其自举签名（未签名 ELF 无法执行，selfsign 不能签自己）；两者皆无时
> 脚本会移除该 selfsign 并回退 binary-sign-tool，或报错提示。

`selfsign` 使用说明（源码见 `eng/ohos-install/selfsign.cs` + `selfsign.csproj`）：

```sh
# 在设备上构建（需要 .NET SDK）：
#   复制 selfsign.cs + selfsign.csproj 到设备，然后：
dotnet publish selfsign.csproj -c Release -r openharmony-arm64   # AOT 单文件
# 或普通模式（需 .NET runtime）：
dotnet publish selfsign.csproj -c Release -p:PublishAot=false

# 用法与 binary-sign-tool 兼容：
selfsign <input_elf> [output_elf] [--force] [--strip]
```

> `selfsign` 是 SDK 内置 `OpenHarmonyCodesign` MSBuild task（`ElfSigner`）的
> 独立单文件版本，算法与官方 `binary-sign-tool` 字节级一致，可在设备上
> 独立运行（不依赖 MSBuild）。已在 qemu（aarch64 OpenHarmony 环境）验证签名结果
> 与官方工具字节级一致。

**预构建版本**（sdk-ohos Release 提供，无需自行编译）：

```sh
# 宿主（x64 Linux，交叉编译机 / CI）—— 签名 OpenHarmony ELF：
#   https://github.com/springmin/sdk-ohos/releases/download/v11.0.100-rc.2.26451.112-openharmony/selfsign-linux-x64
# 设备端（openharmony-arm64，NativeAOT 单文件）—— 在真机上签名：
#   https://github.com/springmin/sdk-ohos/releases/download/v11.0.100-rc.2.26451.112-openharmony/selfsign-ohos-arm64

# 宿主批量预签名（配合 sign-ohos-release.sh）：
sh eng/ohos-install/sign-ohos-release.sh <dir-or-tarball> ...   # SELFSIGN=<path> 指定 selfsign
```

> 两个版本实现同一 `ElfSigner` 算法——输出**字节级一致**、确定性、
> 无设备依赖。宿主 x64 版本已在交叉编译机验证（签名 aarch64 ELF 正常）；
> 设备端版本构建于 NativeAOT 交叉编译，真机运行需 `libc++_shared.so` +
> `libstdc++.so.6` + `libgcc_s.so.1`（后两者随 runtime 的 ILCompiler pack 提供）。

## 4. 验证

```sh
dotnet --list-sdks        # 应显示 11.0.100-rc.2.26451.112
dotnet --list-runtimes    # 应显示 11.0.0-rc.2.26451.112（含 Microsoft.AspNetCore.App）
dotnet --info             # RID: openharmony-arm64

# 编译并运行一个 ASP.NET Core 应用（SDK 已内嵌 aspnetcore runtime）
dotnet new web -o hello && cd hello
dotnet run                # 自动 codesign 产物，开箱即用
```

## 5. 内嵌修复说明（2026-08-26 起）

SDK/Runtime 已内嵌全部 OpenHarmony 沙箱修复，**不再需要**外部 wrapper / LD_PRELOAD shim：

| 修复 | 内嵌方式 |
|---|---|
| SIGSYS（get_mempolicy 被 seccomp 拦截） | runtime `numasupport.cpp` `TARGET_OPENHARMONY` 排除（编译期消灭） |
| JIT W^X 被沙箱拒绝 | SDK runtimeconfig 烘焙 `EnableWriteXorExecute=false` |
| 无系统 libicu | runtime OpenHarmony ICU 后端加载设备 `libhmicuuc.z.so`/`libhmicui18n.z.so` 并读取 `ICU_DATA`（应用由 workload 随 HAP 打包并解压到 `filesDir/icu`） |
| `/tmp` 只读 | runtime 共享内存改走 `Path.GetTempPath()`（TMPDIR 由安装脚本/宿主提供） |
| 构建产物签名 | `OpenHarmonyCodesign` MSBuild task（Build/Publish 后自动；HAP 载荷由 workload 签名） |
| 子进程环境 | `OpenHarmonyEnvironmentDefaults`（W^X/遥测/nologo；Invariant 仅显式 opt-out） |

详见同目录 [`OHOS-内嵌修复-变更记录.md`](OHOS-内嵌修复-变更记录.md)。

## 6. 常见问题

**Q: 报错 `tarball not readable`**
文件在另一个应用的私有沙箱里。用文件管理器把文件移到 `Download` 后重试。

**Q: 报错 `no signing tool available`（selfsign 下载失败 + 无 binary-sign-tool）**
在线安装时脚本会先尝试部署 selfsign；若网络不可用（离线安装本地
tar.gz）且设备没有 binary-sign-tool，两种工具都会缺失。安装
OHOS SDK / harmonybrew（提供 binary-sign-tool），或把预构建
`selfsign-ohos-arm64`（或自行编译的 `selfsign`）放入 PATH 或
`$INSTALL_DIR/selfsign` 后重跑。

**Q: `dotnet --version` 提示 "No SDKs were found"**
装的是 Runtime 包。运行/编译应用需安装 SDK 包（`sh eng/ohos-install/install-dotnet-ohos.sh sdk`）。

**Q: 签名报 `failed=N`**
个别文件签名失败不会中断（仅警告），但 `failed > 0` 会终止安装。重跑脚本即可。

**Q: 构建成功，但 `dotnet run` 报 `Operation not permitted`**
裸 `dotnet build`（不带 `-r`）过去不会启用 `_OpenHarmonyCodeSign`：该开关在 targets
导入时求值，而 `AppHostRuntimeIdentifier` 要到 `ProcessFrameworkReferences` 之后才有值，
于是 apphost 保留了从 runtime pack 复制来的、对改写后内容已失效的签名；设备按
EPERM 拒绝执行（`eng/ohos-install/tests/check-elf-codesign.py` 报 `root mismatch`）。

当前 SDK 源码已修复：
- `_OpenHarmonyResolveCodeSign` 在 `Build`/`Publish` 前重新求值开关，裸 build 与
  `dotnet run` 也会签名；
- build/publish 输出遇到「已失效的外来签名」会强制重签（仍然匹配内容的外来签名保留）。

已发布的 GA SDK 若仍遇到：临时 `eng/ohos-install/selfsign-ohos-arm64 <app> --force`，
或构建时显式加 `-r openharmony-arm64`。HAP 打包路径不受影响。

## RID independence (2026-09-03)

Per review guidance (openharmony must not pretend to be a Linux flavor at the RID
level), the openharmony RID entries in `eng/PortableRuntimeIdentifierGraph.openharmony.json`
no longer `#import linux-musl`:

- `openharmony` → `{"#import": ["any"]}` (independent base RID)
- `openharmony-arm` / `openharmony-arm64` / `openharmony-x64` → `{"#import": ["openharmony"]}` only

Only the portable graph is fork-owned and overridden (`RidGraphOverridePortableJson`); the
legacy `RuntimeIdentifierGraph.json` (runtime.json) is frozen upstream, so the shipped SDK
layout always copies the `Microsoft.NETCore.Platforms` package copy. The SDK resolves RIDs
from the portable graph by default (`UseRidGraph` is false for .NET 8+), so that graph is
the one the port depends on.

Consequences:
- NuGet no longer falls back openharmony → linux-musl packs; a missing openharmony pack is
  now NU1101 (explicit) instead of silently resolving a non-OpenHarmony
  (no `.note.ohos.ident`) artifact that fails at dlopen on device.
- The compile-level linux remap (configureplatform.cmake) is unchanged.
- All openharmony-arm64 asset packs are published for rc.2.26451.112 (runtime,
  ILCompiler, NativeAOT, Host, Crossgen2), so independent resolution works.

To rebuild with the independent graph, `build-ohos-all.sh` injects the portable graph into
the bootstrap SDK copies under `.dotnet/sdk/*/` (RuntimeIdentifierGraph.json /
PortableRuntimeIdentifierGraph.json) when they lack openharmony — a stock bootstrap SDK
never has the fork RIDs. These copies are local bootstrap plumbing; the product layout
carries only the upstream runtime.json plus the overridden portable graph.
