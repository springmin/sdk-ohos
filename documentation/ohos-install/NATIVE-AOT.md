# NativeAOT on OpenHarmony（实验）

> 状态：**实验可用（2026-09-24 在 HarmonyOS 设备上端到端验证；2026-09-29 起镜像
> 与本文更新到 rc.2 线）**。
> 本文覆盖：前置条件、命令、SDK 内部的 RID → pack 解析映射、离线 pack 获取、
> 已复现的验证结果与已知限制。
> rc.2 线环境：SDK `11.0.100-rc.2.26451.112` + workload `1.0.0-preview.28`；本机用
> `~/.dotnet.rc2-fix` + feed（dnceng/离线，见 ohos-workload `docs/rc2-line-notes.md`），
> 默认根 `~/.dotnet` 保留 rc.1 回滚线。

NativeAOT 把托管程序编译成单个原生 ELF（`ilc` 编译 + 原生链接），发布产物
在设备上直接 `execve`，不经过 CoreCLR/JIT —— 因此绕开了 HarmonyOS 对匿名
可执行内存（JIT）的限制。发布输出仍由 SDK 自动签名（`OpenHarmonyCodesign`，本地执行签名）；
打进 HAP 的载荷和 HAP 包由 OpenHarmony workload 的 HAP targets 做分发签名。

---

## 1. 前置条件

| 项 | 要求 |
|---|---|
| SDK | `sdk-ohos` 构建的 SDK，rc.2 线 `11.0.100-rc.2.26451.112` 及之后（RID 图 + ILCompiler/NativeAOT RID 列表已内嵌；rc.1 线 `11.0.100-rc.1.26451.109` 仍可用 rc.1 镜像）。官方 stock SDK 需要叠加 §4 的离线 pack 和 RID 图覆盖 |
| RID | `openharmony-arm64`（对外命名不变；内部解析见 §3） |
| 工具链 | OpenHarmony NDK 的 `clang` + `lld`（harmonybrew：`~/.harmonybrew/bin/clang` 或 DevEco `native/llvm/bin`），`clang` 目标为 `aarch64-unknown-linux-ohos` |
| 运行库 | 设备端 `ilc`（本地 host 编译时使用）需要 `libstdc++.so.6` + `libgcc_s.so.1`，`install-dotnet-ohos.sh` 会自动从 ILCompiler pack 提取部署 |
| Packs | AOT runtime pack + host ILCompiler pack（§4，离线可用） |

## 2. 命令（设备端编译）

```sh
export DOTNET_ROOT=$HOME/.dotnet
export PATH=$DOTNET_ROOT:$PATH

dotnet publish -r openharmony-arm64 -p:PublishAot=true
# 本机 clang 若报 "--compress-debug-sections: LLVM was not built with LLVM_ENABLE_ZLIB"
# （harmonybrew clang 23 的已知构建差异），追加：
dotnet publish -r openharmony-arm64 -p:PublishAot=true -p:CompressSymbols=false
```

输出：`bin/<Config>/net11.0/openharmony-arm64/publish/<AssemblyName>`（单个 ELF，
含 `.codesign` 段）。自包含、无 runtimeconfig，不需要 apphost
（SDK 在 `PublishAot=true` 时把 `_RuntimeIdentifierUsesAppHost` 置为 false）。

Windows/其它桌面 host 交叉编译同理：`dotnet publish -r openharmony-arm64 -p:PublishAot=true`
（host ILCompiler pack 会自动选当前 host 的 RID，例如 `runtime.win-x64.Microsoft.DotNet.ILCompiler`）。

## 3. SDK 内部解析：RID → AOT pack 映射

关键点：**对外 TFM/RID 始终是 `openharmony-arm64`；只有内部 pack 解析经
portable RID 图回落**（`eng/PortableRuntimeIdentifierGraph.openharmony.json`）：

```jsonc
"openharmony-arm64": { "#import": ["openharmony", "linux-musl-arm64"] },  // 新增回落
"openharmony-arm":   { "#import": ["openharmony", "linux-musl-arm"] },
"openharmony-x64":   { "#import": ["openharmony", "linux-musl-x64"] }
```

`ProcessFrameworkReferences`（Microsoft.NET.Build.Tasks）用该图做
`GetBestMatchingRid`：候选集中同时存在 `openharmony-*` 与 `linux-musl-*`
时，**精确匹配的 openharmony pack 优先**；当前 SDK 的 RID 列表不含
openharmony（stock/旧 kit）时，自动选中 `linux-musl-*` 的官方 pack，
而不是报 `NETSDK1203`（目标 RID 不支持 AOT）/`NETSDK1204`（host RID 不支持）。

选中结果（本次验证的 diag 输出）：

```
Best RID for 'Microsoft.DotNet.ILCompiler@11.0.0-rc.1.26425.128' is 'linux-musl-arm64'
Added PackageDownload for Microsoft.NETCore.App.Runtime.NativeAOT.linux-musl-arm64@11.0.0-rc.1.26425.128
        for cross-targeting compilation for openharmony-arm64
```

> 上例为 rc.1 线（26425.128 回落）实测留档。rc.2 线的 host ilc =
> `Microsoft.DotNet.ILCompiler@11.0.0-rc.2.26451.112`，精确匹配镜像的
> `runtime.openharmony-arm64…` 包（rc.2 镜像不含 `linux-musl` 回落件，见 §4）。

| 角色 | 当前 SDK（优先精确匹配） | 回落（stock/旧 SDK） |
|---|---|---|
| host ILCompiler pack | `runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler` | `runtime.<hostRID>.Microsoft.DotNet.ILCompiler`（如 `linux-musl-arm64` / `win-x64`） |
| target AOT runtime pack | `Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64` | `Microsoft.NETCore.App.Runtime.NativeAOT.linux-musl-arm64` |
| 主 runtime pack（非 AOT） | `Microsoft.NETCore.App.Runtime.openharmony-arm64` | 不受影响（workload 提供） |

## 4. 离线获取 pack

`springmin/sdk-ohos` Release **`aot-packs-11.0.0`** 镜像 GA 线的三件包（`SHA256SUMS`
随附；来源 = `runtime-ohos` GA 构建 + `BuildIntegration` 的 OpenHarmony 补丁）：

| 资产 | 用途 | sha256 |
|---|---|---|
| `Microsoft.DotNet.ILCompiler.11.0.0.nupkg` | host build integration（**GA 必带**；把 `openharmony` 映射到 ilc 接受的 `linux`、默认 `LinkerFlavor=lld`、并跳过 OpenHarmony 不提供的 `System.Net.Security.Native`） | `d21cca99892c1566d4c30df3a93bffea770137571d844e32222b570acd9d64e8` |
| `Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64.11.0.0.nupkg` | 目标 NativeAOT runtime pack（28,243,231 B） | `8356aa9a622416e4e1a021ac209ed9aef15d6e64a8392e8d10f9a3fe8680c27b` |
| `runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler.11.0.0.nupkg` | 目标 ilc（43,808,331 B） | `ab39912cc496fb205d22a4a1e1ae66bc25c3bd3f61060adcea9f40d72754a2fc` |

> **GA host ILCompiler 补丁（2026-11-12）**：stock SDK 自带 nuget.org 的
> `Microsoft.DotNet.ILCompiler/11.0.0` build-integration，不含 OpenHarmony 补丁——
> `ilc` 会收到 `--targetos:openharmony`（直接拒绝）、链接器默认 `bfd`，并索要
> OpenHarmony 未构建的 `libSystem.Net.Security.Native.a`。镜像里的同版本 host 包用
> runtime-ohos `src/coreclr/nativeaot/BuildIntegration` 的两个 targets 替换：
> `SingleEntry.targets` 把 `openharmony` 映射到 `linux`（libc flavor 仍为 `musl`），
> `Microsoft.NETCore.Native.Unix.targets` 增加 `LinkerFlavor=lld`、`CrossCompileAbi=ohos`，
> 并在 `openharmony` 下移除 `System.Net.Security.Native`。因此 GA AOT publish 不再需要
> `-p:IlcTargetOS=linux` / `-p:LinkerFlavor=lld` / 手工补 `.a`。
> NuGet 会优先复用 `~/.nuget/packages/microsoft.dotnet.ilcompiler/11.0.0` 的缓存；
> `fetch-nativeaot-packs.sh` 在发现该缓存仍是 stock（build targets 无 `openharmony`）时
> 会删除它，下一次 restore 从本 feed 解包镜像件。
>
> **Provenance / CI gate（2026-11-12；2026-11-13 更新）**：当前 GA 资产
> `Microsoft.DotNet.ILCompiler.11.0.0.nupkg`（sha256 `d21cca99...`）是对 stock
> `Microsoft.DotNet.ILCompiler/11.0.0` nupkg 的 repack：保留 nuspec 和其余 build 文件，
> 替换上述两个 targets，并移除 stock 的 `.signature.p7s`（所以包本身未签名；release
> SHA 锚与 AOT release asset 是信任根）。从下一次 runtime 构建开始，
> `ohos-full-build.yml` 会收集 `nativeaot-packages.proj` 在 `BuildHostTools=true` 下
> 产出的 host pack 并发布到 `aot-packs-<RT_VERSION>`；该包直接携带 fork 的
> BuildIntegration targets，不再需要 repack，届时重 pin `versions.env` 与 provenance SHA。
> `eng/ohos-install/tests/test-aot-host-provenance.sh` 校验 SHA + 两个 targets 的
> openharmony 映射；`.github/workflows/ohos-aot-host-provenance.yml` 下载 release asset
> 并执行该检查。
>
> **11.0.1+ 的 host ilc（2026-11-20）**：`build-ohos-all.sh` 不再把目标 ilc 装进
> `runtime.<hostRID>.Microsoft.DotNet.ILCompiler`，而是用 runtime 的
> `ILCompiler_inbuild` 重编 host 编译器（host apphost +
> `libclrjit_universal_arm64_x64.so` 交叉 JIT），并校验 `tools/ilc` 的 ELF 架构后
> 重组同一个包；`aot-packs-*` 也开始镜像该 host ilc。桌面交叉发布因此不再依赖
> stock nuget.org host ilc，`pack-sdk.sh` 的自签名发布也不再过滤该包、不再回退
> dnceng 的官方 x64 ilc。`fetch-nativeaot-packs.sh` 按 `HOST_RID` 只取本机可执行
> 的 host ilc（设备 `openharmony-arm64`，linux-x64 桌面取 `linux-x64`），
> `--list` 可预览选择结果。

`springmin/sdk-ohos` Release **`aot-packs-11.0.0-rc.2`** 镜像了 rc.2 线的两件原生包
（`SHA256SUMS` 随附、asset id `597667550`；来源 = `runtime-ohos`
`feature/openharmony` 的 rc.2 线构建）：

| 资产 | 用途 | sha256 |
|---|---|---|
| `Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64.11.0.0-rc.2.26451.112-struct1.nupkg` | 设备端目标 runtime pack（原生，推荐；asset id `607541145`） | `09345f9515612f2b090fd0e0f54c815156105127cc1686240a3cad8521dab11c` |
| `runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler.11.0.0-rc.2.26451.112.nupkg` | 设备端 host ilc（原生，推荐；asset id `597667138`） | `1c518a461cdb6d76640561b97170c2dc7d0e75fb55b475d00944a2e3cd7e67cd` |

> **`.105` 线（当前默认）**：`aot-packs-11.0.0-rc.2.26504.105` 镜像 `.105` 官方重切的
> 两件（来源 = `runtime-ohos` `v11.0.0-rc.2.26504.105-openharmony` 同名资产，
> 字节一致）：
>
> | 资产 | 用途 | sha256 |
> |---|---|---|
> | `Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64.11.0.0-rc.2.26504.105.nupkg` | 设备端目标 runtime pack（28,269,716 B） | `cfd2eab682d8200a2c6745a42eb6d0ed8ba2d84b189ae9a6652c57b24038ac46` |
> | `runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler.11.0.0-rc.2.26504.105.nupkg` | 设备端 host ilc（43,828,764 B） | `04c239af6c594c3cca93e1cf3f1a4fd94c7b69d6a5ff351c75ab27771a4af425` |
>
> 本线为结构修复后的全新构建（无 `-struct1` 后缀）。脚本按 `AOT_PACKS_VERSION`
> （默认 = `RT_VERSION`）自动选线；未映射的线 **fail-closed**（列出已知线，不静默取
> 旧线资产——kit #57 NU1100 即此坑）。`--crossgen2` 另取
> `crossgen2-packs-11.0.0-rc.2.26504.105`（JIT R2R 用，`11f87f0c…`）。

> **`-struct1` 是 rc.2 runtime pack 的「结构修复后重出」件**（28,905,116 B）：原
> `...rc.2.26451.112.nupkg`（`46d221f2…`）由 2026-09-27 的静态 OpenSSL 全量构建产出，
> 其静态 `libSystem.Security.Cryptography.Native.OpenSsl.a` 缺 `opensslshim.c.o`
> （`nm --defined-only … | grep -cE 'local_(EVP|SSL|X509)'` = 0），NativeAOT 把该
> 归档链进 app 后凡用到 crypto 即链接/`dlopen` 失败（undefined `EVP_*`/`X509_*`）；
> 旧的 `-r2` 只是人工重打该归档。`-struct1` 由结构修复后的 mainline 以同一
> `build-native.sh -linkstaticopenssl` 路径重编归档后重出（对象库拆分：共享 `.so`
> 仍静态链 OpenSSL、静态 `.a` 带 shim；与 `-r2` 36 成员/1118 定义符号全同），
> **不再需要 `-r2`**（原包与 `-r2` 保留为历史、不再钉锚）。fetch 脚本会做同一判据的
> 内容校验（`OpenSSL shim OK (5/5 …)`），无 shim 的包会被拒绝。
> 包 id/版本不变（仍为 `11.0.0-rc.2.26451.112`）。若本机 NuGet 缓存里已有旧的 `.112`
> 包，重新 publish 前先删
> `~/.nuget/packages/microsoft.netcore.app.runtime.nativeaot.openharmony-arm64/11.0.0-rc.2.26451.112`
> （NuGet 按 id+版本复用缓存，不会因为 feed 换件而重新解包）。
>
> **结构性修复（2026-10-03）**：`LinkStaticOpenSsl=true` 已按目标拆分对象库——
> 共享 `.so` 静态链 OpenSSL，AOT 静态归档改用 `FEATURE_DISTRO_AGNOSTIC_SSL_STATIC=1`
> 的对象集（仍带 dlopen shim）。`build-ohos-all.sh` 在主构建后校验 libs 布局归档、
> 在 NativeAOT sfxproj 后校验 nupkg 内归档（缺 shim 直接构建失败），fetch 内容校验
> 保留为发布端防线；后续构建不再需要人工 `-r2` 重打（rc.2 线已按此重出为 `-struct1`，
> 见上）。另见 runtime-ohos `docs/plans/2026-10-03-ohos-aotpack-structural.md` 与
> `docs/plans/2026-10-03-ohos-aotpack-rebuild.md`。
>
> **OpenHarmony 12+ direct archive（2026-12-19 与 CoreCLR 对齐）**：共享 crypto `.so`
> 与 NativeAOT 静态 `.a` 都使用 `FEATURE_DISTRO_AGNOSTIC_SSL=0`（无 `opensslshim.c.o`）；
> 12+ 运行时 pack 直接提供该 direct archive，静态 app 通过
> `StaticOpenSslLinking=true` + 匹配的 `libssl.a`/`libcrypto.a` 链接。`build-ohos-all.sh`
> 与 `fetch-nativeaot-packs.sh` 的内容校验同时接受 12+ direct archive（0 个 `local_*`
> 且含未解析 OpenSSL 符号）和旧 11.x dlopen shim（≥5 个 `local_*`），损坏/混杂归档拒绝。
> clean-machine 矩阵按 direct archive + static OpenSSL 3.5.10 验证（默认 shim 模式不再作为
> 12+ 的 AOT 路径）；`FEATURE_DISTRO_AGNOSTIC_SSL_STATIC` 仅保留为 fork-only 显式 legacy
> 拆分开关。
>
> **2026-12-19 CI 全链路验证**：runtime `allpacks` run `50489877861` SUCCESS（feed artifact
> `17311880564`，direct `.a` 无 `opensslshim.c.o`、569 个未解析 OpenSSL 符号）；SDK 标准全产品构建
> run `50494228448` SUCCESS（SDK tarball SHA-256 `a3c2506155...`，4858 entries，shared shim
> OpenSSL 3.5.10）；用新 SDK/feed/workload bundle (`ci-openharmony-workload-12-r5`) 执行本
> clean-machine 脚本 **PASS**（fresh/clean/no-op `67e802bd...`、changed `4c447b50...`、
> override `3f1e89c0...`，均 AArch64、6,265,184 B、`NEEDED` 仅 `libc.so`、OpenSSL 3.5.10
> 静态链接；恢复的 runtime-pack archive 为 direct）。`ohos-standard-full-build.yml` 的默认
> workload pin 已固化到 `ci-openharmony-workload-12-r5`（SHA-256 `8bc7a23b...`），默认
> `buildid` 为 `20261219.3`。2026-12-21 起开发工作流 pin 已更新到
> `ci-openharmony-workload-12-r7` / `1.0.21`（SHA-256 `ebe45649...`，Sdk pack 1.0.8 含
> TZDIR staging/host；r6/1.0.20 因同版本 pack 升级跳过而由 r7 取代），r5 仍是不可变历史预发布资产。

> rc.1 线镜像 **`aot-packs-11.0.0-rc.1`** 保留（含 `linux-musl` / `win-x64` 官方回落件；
> 旧 SDK 或需要映射回落路径时用 `AOT_PACKS_TAG=aot-packs-11.0.0-rc.1`）。

一键下载（校验 sha256 后放入本地 feed）：

```sh
# 默认按当前线（RT_VERSION）解析镜像并下载到 ./aot-packs；也可传目标目录或本地文件所在目录
sh eng/ohos-install/fetch-nativeaot-packs.sh [目录]
# JIT R2R（PublishReadyToRun）另需 Crossgen2 pack 时：
sh eng/ohos-install/fetch-nativeaot-packs.sh --crossgen2 [目录]

# 然后把该目录加为 NuGet 源（项目级 NuGet.config）：
#   <add key="aot-packs" value="/绝对路径/aot-packs" />
# 或在命令行：dotnet restore --source /绝对路径/aot-packs
```

> 脚本先直连 github.com，失败自动回退 `https://gh-proxy.com/<url>`
> （可用 `AOT_PACKS_PROXY=` 关闭或换成其它镜像）；每个资产都用
> `versions.env` 里的 `aot_pack_sha256` 锚校验，截断/替换的下载会被拒绝，
> 并额外校验 OpenHarmony runtime pack 的 OpenSSL crypto archive 形态（12+ direct
> archive 或旧 11.x dlopen shim；损坏/混杂归档拒绝入 feed）
> （本环境下直连 release-assets CDN 会 TLS 超时/截断，代理回退已验证）。
> 镜像缺失/未映射时脚本 fail-closed，并给出 `--local <dir>` 或补镜像的明确指引。

> 网络受限时可用镜像 `https://api.nuget.org` → `https://nuget.azure.cn`
> （flatcontainer 重定向）。GA `aot-packs-11.0.0` 含三件（host build integration +
> 目标 runtime pack + 目标 ilc）；rc.2 镜像只含两件 openharmony 原生包：需要
> `linux-musl`/`win-x64` 回落件时用 rc.1 tag 的「等同重打包」资产（仅改 nuspec
> 版本串，内容不变）或从 nuget.org 直接还原。

## 5. 已知限制

- **设备端 `linux-musl` ilc 不可执行**：官方 `runtime.linux-musl-arm64...ilc`
  在 HarmonyOS 上触发 SIGSYS（syscall 限制），且未签名时 `execve` 返回
  `EACCES`。设备端请使用本机构建的 `runtime.openharmony-arm64...ILCompiler`
  （本仓库镜像资产），它带平台修复且可直接运行。
- **映射 RID 的 pack 路径**：当 SDK 回落到 `linux-musl-*` 目标 pack 时，
  ilc targets 仍按 `$(RuntimeIdentifier)` 拼 `runtimes/openharmony-arm64/...`
  路径，需要 runtime-ohos 侧 `SingleEntry.targets` 同步按解析 RID 取路径
  （平台切片工作，另行推进）。
- **`-gz=zlib`**：部分 clang 构建未启用 zlib，需 `-p:CompressSymbols=false`
  （仅影响调试符号压缩，不影响产物运行）。
- **未签名的 NuGet 工具**：设备上执行的任何 ELF（包括 ilc）都必须有
  `.codesign` 段；`install-dotnet-ohos.sh` 会对安装目录内 ELF 签名，
  NuGet 缓存中的第三方 ilc 需 `selfsign`/`binary-sign-tool` 手动补签。
- **MAUI 平台切片**：`UseOpenHarmony`、`OpenHarmonyMauiAppHost` 等仍在
  `maui-ohos` 分支开发中；本文的验证基于普通 console 项目。

## 6. 已复现的验证

### 6.1 rc.1 线（2026-09-24）

环境：HUAWEI MateBook Pro（HarmonyOS 7.0.0.105），SDK
`11.0.100-rc.1.26451.109`（`dotnet-ohp-test` 安装），harmonybrew clang 23.1.1。

```text
$ dotnet publish -r openharmony-arm64 -p:PublishAot=true \
    -p:BundledRuntimeIdentifierGraphFile=eng/PortableRuntimeIdentifierGraph.openharmony.json \
    -p:CompressSymbols=false
  probe -> .../openharmony-arm64/publish/
$ ./bin/Release/net11.0/openharmony-arm64/publish/probe
hello aot openharmony
```

- 解析阶段（stock RID 列表模拟）：不再出现 NETSDK1203/1204，日志显示选中
  `linux-musl-arm64` 的 host ilc 与 `Microsoft.NETCore.App.Runtime.NativeAOT.linux-musl-arm64`。
- 原生路径：解析到 `runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler` +
  `Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64`，ilc 编译、链接、
  签名全部成功，产物在 Publish 后可直接运行。
- 离线路径：清空 NuGet 缓存，仅以 release `aot-packs-11.0.0-rc.1` 的
  `feed-real/` + workload `.feed` 为源，重新 publish 并运行成功。

### 6.2 rc.2 线（2026-09-29 起）

- 命令与判定同 §2/§3（rc.2 host ilc = `11.0.0-rc.2.26451.112`）；publish/链接/签名
  路径在本机（`~/.dotnet.rc2-fix`，SDK `.112` + workload `preview.28`）已复验，真机
  可启动出画（RSTree `ohos_dotnet_surface` buffer=1）。
- **设备复验包**：rc.2 工具链出的 AOT haps = `aot-haps-v3-rc2.tar.gz`（随
  `device-test-kit` release 发布，asset **599996905**，18,185,012 B / sha256
  `3d24f716fe564bc39151b3fa53ab827884d6e6f71d5be5ca28f2da9c9e638423`；已签 hap
  `332f2d8bb549c2739dbedb5796cab89d706cf543d16ad72bce168b14c1f90f5b`、未签
  `4e3f0b1ad0f861d565d59eaee2002e517b7f419ea3c816b0db1b3b778bef83ac`；本机真机出画已验证，
  RSTree `ohos_dotnet_surface` buffer=1）——以 release 页与随附 `.sha256` 为准。

## 7. Workload / CLI 开关评估

- **workload 无需改动**：AOT 的 host ILCompiler pack 与 target NativeAOT
  runtime pack 是 restore 期的 `PackageDownload`/runtime pack，不是 workload
  pack；OpenHarmony workload（`Microsoft.OpenHarmony.Sdk` 等）只提供
  Ref/Runtime/Sdk，无需新增 pack 定义或 `RuntimeHostConfigurationOption`。
- **`UseAppHost` 无需改动**：SDK 在 `PublishAot=true` 时已经令
  `_RuntimeIdentifierUsesAppHost=false`（`Microsoft.NET.RuntimeIdentifierInference.targets`），
  AOT 产物本身就是可执行体，不需要 apphost。
- **`src/Cli/dotnet-aot` 无需同步**：它是 SDK 自身 NativeAOT 构建用的 host
  （`dn`），不参与用户项目的 publish；fork 已按 Arcade 移除
  `eng/common/native/NativeAotSupported.props` 的 OpenHarmony 拒绝条件，
  `dotnet-aot` 的布局发布仍由 `src/Layout/Directory.Build.props` 的
  `_DotnetAotTargetOSSupported` 白名单显式控制（未把它伪装成
  `NativeAotSupported` gate）。
- **stock SDK（官方 SDK + workload）**：SDK 的 RID 列表不含 openharmony，可
  显式指向随仓库发布的 RID 图并加上镜像 feed：

  ```sh
  dotnet publish -r openharmony-arm64 -p:PublishAot=true \
      -p:BundledRuntimeIdentifierGraphFile=<repo>/eng/PortableRuntimeIdentifierGraph.openharmony.json
  # NuGet.config 加 <add key="aot-packs" value=".../aot-packs" />
  ```

  该路径按 §3 回落到 linux-musl pack（host 为 win-x64 时用 rc.1 tag 镜像的
  `runtime.win-x64...ilc`，或 nuget.org 官方包）。若希望 stock SDK 直接认
  openharmony pack，可在
  workload manifest targets 中用 `KnownILCompilerPack Update` 追加 openharmony
  RID（跟随 ohos-workload 发版）——当前版本未包含，作为后续增强。

