#!/usr/bin/env bash
# =============================================================================
# APatch 云编译脚本，只做以下十三件事：
#   1. 包名 me.bmax.apatch -> com.mi.apatch
#      （namespace + applicationId + Java/AIDL 目录 + Manifest + proguard +
#       JNI FindClass 斜杠路径 + Rust DEFAULT_PACKAGE 全量同步）
#   2. 版本号固定：versionCode = 7758258，versionName = 1.0
#      （Gradle getVersionCode/getGitDescribe 与 apd VERSION_CODE/VERSION_NAME
#       全部写死，不依赖 git 哈希 / commit 数 / version.properties epoch，且无 v 前缀；
#       主界面 HomeAPatch.kt 里拼的 "v" 前缀也一并去掉）
#   3. 只编译 KernelPatch 最新版（0.14.0），去掉旧版兼容：
#      downloadCompatKpatch（0.10.7 kpatch）、util_functions.sh 写死的
#      0.10.4/164、libkpatch.so 及 su 回退链
#   4. 检查更新默认关闭：SettingsViewModel / Home.kt 启动检查与 listener /
#      SettingsUiState 三处默认值同步为 false（只改一处仍会联网检测）；
#      设置页开关保留，用户可手动打开
#   5. 让内核认这个改了包名的管理器（否则修补 boot 后拿不到 ROOT）：
#      直接拉 KernelPatch release 里现成的 kpimg-android，无需编译源码，对其
#      硬编码的 trusted_managers[] 做 96 字节替换：包名 -> com.mi.apatch，
#      证书摘要 -> 本轮生成的 keystore 的 X.509 DER SHA-256。密钥现场生成、
#      无需任何 Secret/仓库文件；APK 与 kpimg 用同一把钥匙即自洽。
#      代价：每轮编译都要重新修补并刷入 boot，且不能覆盖安装旧包。
#   6. 设置页精简：语言选项隐藏（原有行为不变），发送日志与卸载入口连同
#      相关对话框一并剔除（主界面 HomeAPatch.kt 的卸载入口不动，只删设置页里的）
#   7. 导航栏精简：系统模块（APM）入口剔除，Miuix 主界面卡片点击改跳超级用户页，
#      标题同步改成"超级用户"、数量改取 suCount（不再显示"系统模块"+APM 数量）；
#      底栏图标统一处理见第 10 条（不再单独替换内核模块图标）
#   8. 页面切换全部直接跳转：pager 用 scrollToPage 瞬时切页（不再滚过中间页）、
#      去掉滑屏滚动动画与 NavHost 转场动画，userScrollEnabled 保持 false
#   9. 模糊效果默认关闭：MainActivity 启动读取 / Backdrop 全局初始值 /
#      ThemeState / ThemeViewModel 四处同步为 false（开关保留，可手动打开）
#  10. 底部导航栏图标统一为"模糊效果"图标：Home / SuperUser / KModule / Settings
#      四个页面的选中与未选中（共 8 个槽位）全部换成主题页"模糊效果"开关
#      在用的 Icons.Filled.BlurOn（上游已 import，编译必过）；
#      BOTTOM_BAR_ICON 可改成 Icons.Rounded.Dashboard 等 material-icons-extended 图标
#  11. 底栏顺序固定为 主页 - 超级用户 - 内核模块 - 设置：
#      BottomBarDestination 枚举整体重排（三套导航栏 + pager 共用这份顺序，
#      无硬编码页索引，改枚举即全量生效）
#  12. 语言仅留原版英文和简体中文（不改设置页：语言选项仍按第 6 条隐藏）：
#      arrays.xml 两个数组裁成 跟随系统 / English / 简体中文 三项，
#      删掉其余 42 个 values-* 翻译目录，只保留 values（英文）、values-night、
#      values-zh-rCN；localeConfig 显式声明 en 与 zh-CN，关闭 AGP 自动生成。
#      系统设置里的"应用语言"列表因此只列 English / 简体中文（+ 系统默认）
#  13. 界面风格固定 Miuix、隐藏 APatch 选项：UiMode.fromValue 兜底改 Miuix，
#      LocalUiMode 默认值、ThemeState.uiMode、loadSettings 与 setUiMode 全部锁 Miuix，
#      两套主题页的"界面风格"下拉只列 Miuix（不再出现 APatch / 不再能切回去）
#
# 用法：  bash cloud-build.sh [源码根目录]      （默认当前目录 / $GITHUB_WORKSPACE）
# 环境变量：
#   NEW_PKG             新包名，默认 com.mi.apatch
#   FIXED_VERSION_NAME  固定版本名，默认 1.0
#   FIXED_VERSION_CODE  固定版本码，默认 7758258
#   REQUIRE_KP_VERSION  期望的内核补丁版本，默认 0.14.0
#   BOTTOM_BAR_ICON    底栏统一图标，默认 Icons.Filled.BlurOn（模糊效果开关同款）
# =============================================================================
set -euo pipefail

ROOT="${1:-${GITHUB_WORKSPACE:-$(pwd)}}"
ROOT="$(cd "$ROOT" && pwd)"
export ROOT
export NEW_PKG="${NEW_PKG:-com.mi.apatch}"
export FIXED_VERSION_NAME="${FIXED_VERSION_NAME:-1.0}"
export FIXED_VERSION_CODE="${FIXED_VERSION_CODE:-7758258}"
export REQUIRE_KP_VERSION="${REQUIRE_KP_VERSION:-0.14.0}"
export BOTTOM_BAR_ICON="${BOTTOM_BAR_ICON:-Icons.Filled.BlurOn}"

# 脚本位于仓库内时，全量文本扫描必须跳过自身，否则会覆盖正在执行的脚本文件
# 必须在 cd 之前按原工作目录解析，避免相对路径失效
export SELF_SCRIPT="$(realpath "$0")"
cd "$ROOT"
echo "[*] 源码: $ROOT"
echo "[*] 包名: $NEW_PKG | 版本: $FIXED_VERSION_NAME ($FIXED_VERSION_CODE) | KernelPatch: $REQUIRE_KP_VERSION（仅最新 / 无旧版兼容）"
echo "[*] 底栏统一图标: $BOTTOM_BAR_ICON"

python3 - <<'PY'
import os, re, shutil, pathlib, sys

root = os.environ["ROOT"]
self_script = os.path.abspath(os.environ.get("SELF_SCRIPT", ""))
new_pkg = os.environ["NEW_PKG"]
fixed_name = os.environ["FIXED_VERSION_NAME"]
fixed_code = os.environ["FIXED_VERSION_CODE"]
require_kp = os.environ["REQUIRE_KP_VERSION"]
bar_icon = os.environ["BOTTOM_BAR_ICON"]
if not re.fullmatch(r"Icons\.[A-Za-z]+\.[A-Za-z]+", bar_icon):
    sys.exit("[!] BOTTOM_BAR_ICON 必须是 Icons.<风格>.<图标名>，例如 Icons.Filled.BlurOn")
bar_icon_import = "import androidx.compose.material.icons.%s.%s\n" % (
    bar_icon.split(".")[1].lower(), bar_icon.split(".")[2])
old_pkg, old_path = "me.bmax.apatch", "me/bmax/apatch"
new_path = new_pkg.replace(".", "/")

def rp(p):  return pathlib.Path(root, p)
def read(p): return rp(p).read_text(encoding="utf-8")
def write(p, s): rp(p).write_text(s, encoding="utf-8")

def sub(p, old, new):
    """精确替换；匹配不到直接报错，避免上游代码变动后静默失效"""
    t = read(p)
    if old not in t:
        sys.exit(f"[!] {p}: 未匹配到预期片段，源码结构可能已变化:\n{old[:400]}")
    write(p, t.replace(old, new, 1))

def text_files():
    # 绝不碰脚本自身与 CI 配置：bash 按字节偏移边读边执行，覆盖自身会直接语法错乱
    skip_dirs = {".git", ".gradle", "build", "target", ".idea", ".github"}
    skip_ext = {".so", ".ko", ".a", ".o", ".jar", ".png", ".jpg", ".jpeg",
                ".webp", ".gif", ".zip", ".jks", ".keystore", ".bin", ".ttf"}
    skip_names = {"cloud-build.sh", "cloud-build.yml"}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in skip_dirs]
        for f in filenames:
            p = os.path.join(dirpath, f)
            if os.path.abspath(p) == self_script or f in skip_names:
                continue
            if os.path.splitext(f)[1].lower() in skip_ext:
                continue
            try:
                yield p, open(p, encoding="utf-8").read()
            except (UnicodeDecodeError, OSError):
                continue

# ------------------------------------------------------------------ 0. 校验
for must in ["app/build.gradle.kts", "build.gradle.kts", "apd/build.rs",
             "app/src/main/AndroidManifest.xml", "app/src/main/cpp/version",
             "version.properties", "gradlew"]:
    if not rp(must).exists():
        sys.exit(f"[!] 缺少 {must}，请在 APatch 源码根目录执行本脚本")

header = read("app/src/main/cpp/version")
kp_ver = ".".join(re.findall(r"#define (?:MAJOR|MINOR|PATCH) (\d+)", header))
if len(kp_ver.split(".")) != 3 or kp_ver != require_kp:
    sys.exit(f"[!] 内核补丁版本是 {kp_ver}，不是要求的 {require_kp}；请切到最新版代码再编译")
print(f"[+] 内核补丁版本确认为 {kp_ver}（只编译当前最新代码）")

# ------------------------------------------- 1. 迁移 java / aidl 源码目录
for base in ["app/src/main/java", "app/src/main/aidl"]:
    src, dst = os.path.join(root, base, old_path), os.path.join(root, base, new_path)
    if os.path.isdir(src):
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.move(src, dst)
        print(f"[+] 迁移 {base}/{old_path} -> {base}/{new_path}")
        for d in [os.path.join(root, base, "me/bmax"), os.path.join(root, base, "me")]:
            try: os.rmdir(d)
            except OSError: pass
    elif not os.path.isdir(dst):
        sys.exit(f"[!] 找不到源码目录 {src}（是否已经改过包名？）")

# ---------------------------------------------- 2. 全量文本替换（含 JNI 斜杠路径）
n = 0
for p, t in text_files():
    if old_pkg in t or old_path in t:
        open(p, "w", encoding="utf-8").write(
            t.replace(old_pkg, new_pkg).replace(old_path, new_path))
        n += 1
print(f"[+] 包名文本替换: {n} 个文件（含 JNI / Rust DEFAULT_PACKAGE / proguard）")

# --------------------------------------------------- 3. 显式声明 applicationId
sub("app/build.gradle.kts",
    "    defaultConfig {\n        minSdk = androidMinSdkVersion",
    f'    defaultConfig {{\n        applicationId = "{new_pkg}"\n        minSdk = androidMinSdkVersion')

# ------------------------------------- 4. 版本号固定为 1 / 1.0
# 4.1 根 build.gradle.kts：getGitDescribe()（versionName）不再取 git 短哈希
sub("build.gradle.kts",
    'fun getGitDescribe(): String {\n    return exec("git rev-parse --verify --short HEAD").trim()\n}',
    'fun getGitDescribe(): String {\n'
    '    // Fixed version name, no longer derived from the git commit hash\n'
    f'    return "{fixed_name}"\n'
    '}')
# 4.1b 根 build.gradle.kts：getVersionCode() 不再取 epoch + git commit count
sub("build.gradle.kts",
    'fun getGitCommitCount(): Int {\n'
    '    return exec("git rev-list --count HEAD").trim().toInt()\n'
    '}\n\n', '')
sub("build.gradle.kts",
    'fun getVersionCode(): Int {\n'
    '    val props = java.util.Properties().apply {\n'
    '        File(rootDir, "version.properties").inputStream().use { load(it) }\n'
    '    }\n'
    '    val epoch = props.getProperty("managerVersionEpoch").toInt()\n'
    '    return epoch + getGitCommitCount()\n'
    '}',
    'fun getVersionCode(): Int {\n'
    '    // Fixed version code, no longer derived from epoch + git commit count\n'
    f'    return {fixed_code}\n'
    '}')
# getBranch() 保持项目原样，不动

# 4.2 apd/build.rs：VERSION_NAME 不再取 git describe（含前缀处理逻辑一并移除）
pat_name = re.compile(r'    let version_name = String::from_utf8\(.*?\.to_string\(\);\n', re.S)
rs_t = read("apd/build.rs")
if not pat_name.search(rs_t):
    sys.exit("[!] apd/build.rs: 找不到 VERSION_NAME 的 git describe 代码块")
write("apd/build.rs", pat_name.sub(
    '    // Fixed version name\n' + f'    let version_name = String::from("{fixed_name}");\n',
    rs_t, count=1))

# 4.3 apd/build.rs：VERSION_CODE 不再取 git commit count / version.properties epoch
sub("apd/build.rs", 'use std::process::Command;\n', '')
sub("apd/build.rs",
    '// version.properties at the repo root is the single source of the manager\n'
    '// version code epoch; build.gradle.kts and CI derive theirs from it as well.\n'
    'fn get_version_epoch() -> u32 {\n'
    '    std::fs::read_to_string("../version.properties")\n'
    '        .expect("Failed to read ../version.properties")\n'
    '        .lines()\n'
    '        .find_map(|line| {\n'
    '            line.strip_prefix("managerVersionEpoch=")\n'
    '                .and_then(|v| v.trim().parse().ok())\n'
    '        })\n'
    '        .expect("managerVersionEpoch not found in version.properties")\n'
    '}\n\n', '')
sub("apd/build.rs",
    '    let output = Command::new("git")\n'
    '        .args(["rev-list", "--count", "HEAD"])\n'
    '        .output()?;\n'
    '\n'
    '    let output = output.stdout;\n'
    '    let version_code = String::from_utf8(output).expect("Failed to read git count stdout");\n'
    '    let version_code: u32 = version_code\n'
    '        .trim()\n'
    '        .parse()\n'
    '        .map_err(|_| std::io::Error::other("Failed to parse git count"))?;\n'
    '    let version_code = get_version_epoch() + version_code;\n',
    '    // Fixed version code\n'
    f'    let version_code: u32 = {fixed_code};\n')
sub("apd/build.rs",
    '    // update VersionCode when git repository change\n'
    '    println!("cargo:rerun-if-changed=../.git/HEAD");\n'
    '    println!("cargo:rerun-if-changed=../.git/refs/");\n'
    '    println!("cargo:rerun-if-changed=../app/src/main/cpp/version");\n'
    '    println!("cargo:rerun-if-changed=../version.properties");\n',
    '    println!("cargo:rerun-if-changed=../app/src/main/cpp/version");\n')

# 4.4 apd/build.rs：函数名与 fallback 文案不再提 git
sub("apd/build.rs",
    'fn get_git_version() -> Result<(u32, String), std::io::Error> {',
    'fn get_version() -> Result<(u32, String), std::io::Error> {')
sub("apd/build.rs",
    '    let (code, name) = match get_git_version() {',
    '    let (code, name) = match get_version() {')
sub("apd/build.rs",
    '            // show warning if git is not installed\n'
    '            println!("cargo:warning=Failed to get git version, using 0.0.0");',
    '            // fallback if version resolution ever fails\n'
    '            println!("cargo:warning=Failed to resolve version, using 0.0.0");')

# ------------------------------------- 4.5 主界面版本号不再拼小写 v 前缀
#     上游 HomeAPatch.kt 的 APTopBar subtitle 自己写了 "v${...}"，
#     之前只固定了 versionName / versionCode，没动这层拼接，所以仍显示 v1.0 (1)。
sub("app/src/main/java/" + new_path + "/ui/page/home/HomeAPatch.kt",
    '        subtitle = "v${managerVersion.first} (${managerVersion.second})",',
    '        subtitle = "${managerVersion.first} (${managerVersion.second})",')
print(f"[+] 主界面去掉小写 v 前缀：显示 {fixed_name} ({fixed_code})")

# --------------------------------------------------- 5. 去掉旧版兼容
# 5.1 删掉 0.10.7 compat kpatch 下载任务与 preBuild 依赖
sub("app/build.gradle.kts",
    '// Compat kp version less than 0.10.7\n'
    '// TODO: Remove in future\n'
    'registerDownloadTask(\n'
    '    taskName = "downloadCompatKpatch",\n'
    '    srcUrl = "https://github.com/bmax121/KernelPatch/releases/download/0.10.7/kpatch-android",\n'
    '    destPath = "${project.projectDir}/libs/arm64-v8a/libkpatch.so",\n'
    '    project = project\n'
    ')\n\n', '')
sub("app/build.gradle.kts", '    "downloadCompatKpatch",\n', '')
# kpimg 由本脚本拉取并打过信任表补丁，不能让 Gradle 再下载官方版覆盖
sub("app/build.gradle.kts", '    "downloadKpimg",\n', '')

# 5.2 util_functions.sh 里写死的 0.10.4 / 164 直接删掉
#     这两个 shell 变量在本文件及所有 boot_*.sh 中均未被使用，是 Magisk
#     风格辅助脚本的遗留常量；模块脚本真正用的版本变量是 apd 在
#     get_common_script_envs() 里注入的环境变量，与本文件无关。
sub("app/src/main/assets/util_functions.sh",
    "APATCH_VER='0.10.4'\nAPATCH_VER_CODE=164",
    "# Legacy hardcoded version constants removed (unused here and in boot_*.sh).\n"
    "# Module scripts get APATCH_VER / APATCH_VER_CODE from apd's get_common_script_envs().")

# 5.3 PatchEngine 不再需要 libkpatch.so
sub("app/src/main/java/" + new_path + "/ui/page/patch/utils/PatchEngine.kt",
    'val execs = listOf("libkptools.so", "libbusybox.so", "libkpatch.so", "libbootctl.so")',
    'val execs = listOf("libkptools.so", "libbusybox.so", "libbootctl.so")')

# 5.4 APatchCli.kt：整段重写 su 回退链，去掉 compat kpatch 分支
#     （用完整函数级替换，避免手工删嵌套导致括号不平衡）
cli = "app/src/main/java/" + new_path + "/util/APatchCli.kt"
t = read(cli)
t = t.replace('private fun getKPatchPath(): String {\n'
              '    return apApp.applicationInfo.nativeLibraryDir + File.separator + "libkpatch.so"\n'
              '}\n\n', '', 1)
pat_root = re.compile(r'@JvmOverloads\nfun createRootShell\(.*?\n\}\n(?=\nprivate fun createMainRootShell)', re.S)
new_root = '''@JvmOverloads
fun createRootShell(globalMnt: Boolean = false, requireRoot: Boolean = false): Shell {
    Shell.enableVerboseLogging = BuildConfig.DEBUG
    val builder = Shell.Builder.create().setInitializers(RootShellInitializer::class.java)
    fun buildShell(vararg command: String): Shell {
        val shell = builder.build(*command)
        if (requireRoot && (!shell.isRoot || !shell.isAlive)) {
            shell.close()
            throw NoShellException("Root shell is not available")
        }
        return shell
    }

    return try {
        buildShell(
            SUPERCMD, APApplication.superKey, "-Z", APApplication.MAGISK_SCONTEXT
        )
    } catch (e: Throwable) {
        Log.e(TAG, "su failed: ", e)
        try {
            Log.e(TAG, "retry su: ", e)
            if (globalMnt) {
                buildShell("su", "-mm")
            } else {
                buildShell("su")
            }
        } catch (e: Throwable) {
            Log.e(TAG, "retry su failed: ", e)
            if (requireRoot) throw e
            buildShell("sh")
        }
    }
}
'''
if not pat_root.search(t): sys.exit("[!] APatchCli.kt: 找不到 createRootShell()")
t = pat_root.sub(new_root, t, count=1)

pat_main = re.compile(r'    val shell = try \{.*?\n    \}\n(?=\n    try \{\n        MainShell)', re.S)
new_main = '''    val shell = try {
        builder.build(SUPERCMD, APApplication.superKey, "-Z", APApplication.MAGISK_SCONTEXT)
    } catch (e: Throwable) {
        Log.e(TAG, "su failed: ", e)
        builder.setCommands("su")
        try {
            builder.build()
        } catch (e: Throwable) {
            Log.e(TAG, "retry su failed: ", e)
            builder.setCommands("sh")
            builder.build()
        }
    }
'''
if not pat_main.search(t): sys.exit("[!] APatchCli.kt: 找不到 createMainRootShell() 的 shell 初始化")
t = pat_main.sub(new_main, t, count=1)

pat_try = re.compile(r'fun tryGetRootShell\(\): Shell \{.*?\n\}(?=\n\nfun shellForResult)', re.S)
new_try = '''fun tryGetRootShell(): Shell {
    Shell.enableVerboseLogging = BuildConfig.DEBUG
    val builder = Shell.Builder.create()
    return try {
        builder.build(
            SUPERCMD, APApplication.superKey, "-Z", APApplication.MAGISK_SCONTEXT
        )
    } catch (e: Throwable) {
        Log.e(TAG, "su failed: ", e)
        try {
            Log.e(TAG, "retry su: ", e)
            builder.build("su")
        } catch (e: Throwable) {
            Log.e(TAG, "retry su failed: ", e)
            builder.build("sh")
        }
    }
}'''
if not pat_try.search(t): sys.exit("[!] APatchCli.kt: 找不到 tryGetRootShell()")
t = pat_try.sub(new_try, t, count=1)
write(cli, t)
# 括号平衡自检：去掉注释与字符串后检查 {} () []
def balanced(s):
    s = re.sub(r'//[^\n]*', '', s)
    s = re.sub(r'"(?:\\.|[^"\\])*"', '""', s)
    st = []
    pairs = {')': '(', '}': '{', ']': '['}
    for c in s:
        if c in '({[': st.append(c)
        elif c in ')}]':
            if not st or st.pop() != pairs[c]: return False
    return not st
if not balanced(t): sys.exit("[!] APatchCli.kt: 括号不平衡，停止构建")
# 5.5 清掉可能残留的 compat so
p = rp("app/libs/arm64-v8a/libkpatch.so")
if p.exists(): p.unlink()
print("[+] 已移除旧版兼容：0.10.7 compat kpatch / 0.10.4 写死值 / libkpatch su 回退链")

# ------------------------------------------- 6. 检查更新默认关闭
#      三处默认值必须同步，只改 SettingsViewModel 是不够的：
#      Home.kt 的 rememberCheckUpdate() 另读一份 prefs，首次启动 prefs 里
#      还没有 check_update 键时它按 true 返回，HomeScreen 的 LaunchedEffect
#      就会调 viewModel.checkUpdate() 联网检查（开关显示关、实际仍在查）。
#      SettingsRepositoryImpl.prefs 就是 APApplication.sharedPreferences，
#      是同一份 prefs，所以用户手动打开开关写入 true 后，listener 仍能收到。
vm = "app/src/main/java/" + new_path + "/ui/page/settings/SettingsViewModel.kt"
if not rp(vm).exists():
    sys.exit(f"[!] 缺少 {vm}，无法修改检查更新默认值")
t = read(vm)
old = 'checkUpdate = settingsRepo.getBoolean("check_update", true),'
if old not in t:
    sys.exit("[!] SettingsViewModel.kt: 检查更新默认值定位失败")
write(vm, t.replace(old, 'checkUpdate = settingsRepo.getBoolean("check_update", false),', 1))

home_kt = "app/src/main/java/" + new_path + "/ui/page/home/Home.kt"
sub(home_kt, 'initialValue = prefs.getBoolean("check_update", true)',
    'initialValue = prefs.getBoolean("check_update", false)')
sub(home_kt, 'if (key == "check_update") value = p.getBoolean(key, true)',
    'if (key == "check_update") value = p.getBoolean(key, false)')

sub("app/src/main/java/" + new_path + "/ui/page/settings/SettingsUiState.kt",
    "val checkUpdate: Boolean = true,", "val checkUpdate: Boolean = false,")
print("[+] 检查更新默认关闭（SettingsViewModel / Home.kt 启动检查与 listener / SettingsUiState 三处同步）")

# ------------------------------------------------------- 6.5 设置页精简
#      两套 UI（APatch / Miuix）都要处理，否则另一种主题下入口还在。
#      语言：继续隐藏语言选项（原有行为不变），SettingsViewModel.updateLanguage
#      等逻辑保留（无引用不影响编译）；6.9 段的语言裁剪只作用于包内资源与
#      系统"应用语言"列表，不会把设置页里的语言入口改回来。
#      发送日志 / 卸载：入口 + 对话框 + 枚举项 + when 分支整条链一起删。
def drop(t, old, label):
    if old not in t:
        sys.exit(f"[!] {label}: 未匹配到预期片段，源码结构可能已变化")
    return t.replace(old, "", 1)

def drop_re(t, pat, label):
    new, n = re.subn(pat, "", t, count=1, flags=re.S)
    if n != 1:
        sys.exit(f"[!] {label}: 正则未匹配到预期片段，源码结构可能已变化")
    return new

def drop_imports(t, lines):
    """只删正文里确实不再使用的 import；上游若把该组件复用到别处会自动保留。
    不能无条件删：上游重构后组件可能被同页别的设置项继续引用，删了就是
    compileReleaseKotlin 的 Unresolved reference（Gradle BUILD FAILED）。"""
    for line in lines:
        sym = line.strip().removeprefix("import ").split(" as ")[-1].split(".")[-1].strip()
        body = "\n".join(l for l in t.splitlines() if not l.startswith("import "))
        if sym and re.search(r"\b" + re.escape(sym) + r"\b", body):
            continue
        t = t.replace(line, "")
    return t

sd = "app/src/main/java/" + new_path + "/ui/page/settings/"

# ---- SettingsAPatch.kt ----
f = sd + "SettingsAPatch.kt"
t = read(f)
t = drop(t, """    var showUninstallDialog by remember { mutableStateOf(false) }

    if (showUninstallDialog) {
        UninstallDialogAPatch(
            isJailbreak = uiState.isJailbreak,
            onDismiss = { showUninstallDialog = false },
        )
    }

""", "SettingsAPatch.kt: 卸载状态/弹窗")
t = drop(t, """                // language
                val languagesValues = stringArrayResource(R.array.languages_values)
                DropdownItemAPatch(
                    title = stringResource(R.string.settings_app_language),
                    summary = stringResource(R.string.settings_app_language_summary),
                    items = stringArrayResource(R.array.languages).toList(),
                    selectedIndex = uiState.currentLanguageIndex,
                    icon = Icons.Filled.Translate,
                    onSelectedIndexChange = { index ->
                        val tag = if (index == 0) "" else languagesValues[index]
                        viewModel.updateLanguage(context, tag, index)
                    }
                )
""", "SettingsAPatch.kt: 语言选项")
t = drop(t, """                // save log
                ActionItem(
                    title = stringResource(R.string.send_log),
                    summary = stringResource(R.string.send_log_summary),
                    icon = Icons.Filled.BugReport,
                    onClick = { viewModel.showDialog(SettingDialogType.SEND_LOG) }
                )

""", "SettingsAPatch.kt: 发送日志入口")
t = drop(t, """                // uninstall
                if (uiState.isApatchInstalled) {
                    ActionItem(
                        title = stringResource(R.string.home_dialog_uninstall_title),
                        summary = stringResource(R.string.mode_uninstall_method_all_summary),
                        icon = Icons.Rounded.DeleteForever,
                        onClick = { showUninstallDialog = true }
                    )
                }

""", "SettingsAPatch.kt: 卸载入口")
t = drop_re(t, r'\n@Composable\nprivate fun UninstallDialogAPatch\(.*\Z',
            "SettingsAPatch.kt: 卸载对话框函数")
t = drop_imports(t, [
    "import androidx.compose.material.icons.filled.BugReport\n",
    "import androidx.compose.material.icons.filled.Translate\n",
    "import androidx.compose.material.icons.rounded.DeleteForever\n",
    "import androidx.compose.ui.res.stringArrayResource\n",
    "import androidx.compose.runtime.saveable.rememberSaveable\n",
    "import androidx.compose.runtime.mutableStateOf\n",
    f"import {new_pkg}.ui.component.UninstallType\n",
    f"import {new_pkg}.ui.page.patch.PatchMode\n",
    f"import {new_pkg}.ui.component.settingsitem.DropdownItemAPatch\n",
])
write(f, t)

# ---- SettingsMiuix.kt ----
f = sd + "SettingsMiuix.kt"
t = read(f)
t = drop(t, """    val showUninstallDialog = remember { mutableStateOf(false) }
    UninstallDialog(
        show = showUninstallDialog.value,
        isJailbreak = uiState.isJailbreak,
        onDismiss = { showUninstallDialog.value = false }
    )

""", "SettingsMiuix.kt: 卸载状态/弹窗")
t = drop(t, """                    // language
                    val languagesValues = stringArrayResource(R.array.languages_values)
                    DropdownItem(
                        title = stringResource(R.string.settings_app_language),
                        summary = stringResource(R.string.settings_app_language_summary),
                        items = stringArrayResource(R.array.languages).toList(),
                        selectedIndex = uiState.currentLanguageIndex,
                        icon = Icons.Filled.Translate,
                        onSelectedIndexChange = { index ->
                            val tag = if (index == 0) "" else languagesValues[index]
                            viewModel.updateLanguage(context, tag, index)
                        }
                    )

""", "SettingsMiuix.kt: 语言选项")
t = drop(t, """                    // save log
                    ArrowItem(
                        title = stringResource(R.string.send_log),
                        summary = stringResource(R.string.send_log_summary),
                        icon = Icons.Filled.BugReport,
                        onClick = { viewModel.showDialog(SettingDialogType.SEND_LOG) }
                    )

""", "SettingsMiuix.kt: 发送日志入口")
t = drop(t, """                    // uninstall
                    ArrowItem(
                        title = stringResource(R.string.home_dialog_uninstall_title),
                        summary = stringResource(R.string.mode_uninstall_method_all_summary),
                        icon = Icons.Rounded.DeleteForever,
                        onClick = { showUninstallDialog.value = true }
                    )

""", "SettingsMiuix.kt: 卸载入口")
t = drop_imports(t, [
    "import androidx.compose.material.icons.filled.BugReport\n",
    "import androidx.compose.material.icons.filled.Translate\n",
    "import androidx.compose.material.icons.rounded.DeleteForever\n",
    "import androidx.compose.ui.res.stringArrayResource\n",
    "import androidx.compose.runtime.mutableStateOf\n",
    "import androidx.compose.runtime.remember\n",
    f"import {new_pkg}.ui.component.miuix.UninstallDialog\n",
    f"import {new_pkg}.ui.component.settingsitem.DropdownItemMiuix as DropdownItem\n",
])
write(f, t)

# ---- 发送日志对话框 / 枚举 / when 分支整条链 ----
f = sd + "SettingsUiState.kt"
t = drop(read(f), "    SEND_LOG,\n", "SettingsUiState.kt: SEND_LOG 枚举项")
write(f, t)

f = sd + "SettingsDialogs.kt"
t = drop(read(f), """        SettingDialogType.SEND_LOG -> when (LocalUiMode.current) {
            UiMode.Miuix -> LogDialogMiuix(viewModel)
            UiMode.APatch -> LogDialogAPatch(viewModel)
        }

""", "SettingsDialogs.kt: SEND_LOG 分支")
write(f, t)

f = sd + "SettingsDialogsAPatch.kt"
t = drop_re(read(f),
    r'@Composable\nfun LogDialogAPatch\(.*?(?=@Composable\nfun SelinuxHideWarningDialogAPatch\()',
    "SettingsDialogsAPatch.kt: LogDialogAPatch / LogOptionContent")
write(f, t)

f = sd + "SettingsDialogsMiuix.kt"
t = drop_re(read(f),
    r'@Composable\nfun LogDialogMiuix\(.*?(?=@Composable\nfun ResetSUPathDialogMiuix\()',
    "SettingsDialogsMiuix.kt: LogDialogMiuix")
write(f, t)
print("[+] 设置页精简：语言选项隐藏（保持原有行为）/ 发送日志与卸载整条链剔除（两套 UI）")

def sub_text(t, old, new, label):
    if old not in t:
        sys.exit(f"[!] {label}: 未匹配到预期片段，源码结构可能已变化")
    return t.replace(old, new, 1)

# ------------------------------------------------------- 6.6 导航栏精简
#      BottomBarDestination 是三套导航栏（Miuix 底栏/侧栏 + APatch Dock）共用的
#      数据源，删枚举项、改图标、重排顺序均可一处生效（三套栏与 pager 都按
#      entries 顺序取页，when 分支按枚举名分发，无硬编码页索引）。
#      四个页面的选中/未选中图标统一换成主题页"模糊效果"开关在用的图标。
bb = "app/src/main/java/" + new_path + "/ui/component/bottombar/BottomBar.kt"
t = read(bb)
t = drop(t, """    AModule(
        R.string.apm,
        Icons.Filled.Extension,
        Icons.Outlined.Extension,
        false,
        true
    ),
""", "BottomBar.kt: AModule 枚举项")

# ---- 底栏图标统一：4 个页面 × 选中/未选中 = 8 个槽位全部换成同一个图标 ----
#      行级正则替换，不依赖上游每个条目具体用的图标名；AModule 删掉后正好 8 个。
icon_line = re.compile(r'^        Icons\.[A-Za-z]+\.[A-Za-z]+,$', re.M)
slots = icon_line.findall(t)
if len(slots) != 8:
    sys.exit(f"[!] BottomBar.kt: 预期 8 个图标槽位，实际 {len(slots)}，源码结构可能已变化")
t = icon_line.sub(f'        {bar_icon},', t)
# 原来 filled/outlined 的图标 import 全部作废，只补统一图标那一条
t = re.sub(r'^import androidx\.compose\.material\.icons\.(?:filled|outlined|rounded)\.\w+\n',
           '', t, flags=re.M)
if bar_icon_import not in t:
    t = t.replace("import androidx.compose.material.icons.Icons\n",
                  "import androidx.compose.material.icons.Icons\n" + bar_icon_import, 1)
print(f"[+] 底栏 8 个图标槽位统一为 {bar_icon}（模糊效果开关同款）")

# ---- 底栏顺序：主页 -> 超级用户 -> 内核模块 -> 设置 ----
#      上游是 Home, KModule, SuperUser, AModule, Settings；AModule 删掉后
#      把相邻的 KModule / SuperUser 两块互换即可，其余块原样保留。
k_block = re.search(r'    KModule\(\n.*?\n    \),\n', t, re.S)
s_block = re.search(r'    SuperUser\(\n.*?\n    \),\n', t, re.S)
if not (k_block and s_block):
    sys.exit("[!] BottomBar.kt: KModule / SuperUser 枚举项定位失败")
t = sub_text(t, k_block.group(0) + s_block.group(0),
             s_block.group(0) + k_block.group(0),
             "BottomBar.kt: 底栏顺序重排")
write(bb, t)

# ---- MainScreen.kt：pager 滑动开关与 AModule -> APModuleScreen 分支 ----
ms = "app/src/main/java/" + new_path + "/ui/MainScreen.kt"
t = read(ms)
t = sub_text(t,
    "                userScrollEnabled = availablePages.contains(BottomBarDestination.AModule),\n",
    "                userScrollEnabled = false,\n",
    "MainScreen.kt: userScrollEnabled")
t = drop(t, """                        BottomBarDestination.AModule -> APModuleScreen(
                            modifier = pageModifier,
                            bottomPadding = bottomPadding,
                            isCurrentPage = isCurrentPage
                        )

""", "MainScreen.kt: AModule 分支")
t = drop_imports(t, [f"import {new_pkg}.ui.page.apm.APModuleScreen\n"])
write(ms, t)

# ---- HomeMiuix.kt：主界面卡片的系统模块点击改跳超级用户页（卡片本身保留） ----
#     SuperUser 有 kPatchRequired = true，kpatch 未就绪时 availablePages 里没有它，
#     indexOf 返回 -1 自动跳过，与 onKpmClick 的保护逻辑一致。
hm = "app/src/main/java/" + new_path + "/ui/page/home/HomeMiuix.kt"
t = read(hm)
t = sub_text(t, """                        onApmClick = {
                            val index = availablePages.indexOf(BottomBarDestination.AModule)
                            if (index != -1) navigator.switchToTab(index)
                        },
""", """                        onApmClick = {
                            val index = availablePages.indexOf(BottomBarDestination.SuperUser)
                            if (index != -1) navigator.switchToTab(index)
                        },
""", "HomeMiuix.kt: onApmClick 跳转")
# 卡片文字与数字也要跟着换：只改跳转的话，界面仍显示"系统模块"+系统模块数量，
# 点进去却是超级用户页，语义对不上。R.string.su_title 中文即"超级用户"。
t = sub_text(t, "                        apmCount = uiState.apmCount,\n",
             "                        suCount = uiState.suCount,\n",
             "HomeMiuix.kt: 卡片数量改取 suCount")
write(hm, t)

hsc = "app/src/main/java/" + new_path + "/ui/page/home/HomeStatsCardMiuix.kt"
t = read(hsc)
t = sub_text(t, "    apmCount: Int,\n", "    suCount: Int,\n",
             "HomeStatsCardMiuix.kt: KStatusCard 参数改名")
t = sub_text(t, "                            text = stringResource(R.string.apm),\n",
             "                            text = stringResource(R.string.su_title),\n",
             "HomeStatsCardMiuix.kt: 卡片标题改超级用户")
t = sub_text(t, "                            text = apmCount.toString(),\n",
             "                            text = suCount.toString(),\n",
             "HomeStatsCardMiuix.kt: 卡片数量改 suCount")
write(hsc, t)
print(f"[+] 导航栏：系统模块剔除 / 卡片入口与标题、数量同步改超级用户 / 底栏图标统一 {bar_icon} / 顺序 主页-超级用户-内核模块-设置")

# --------------------------------------------------- 6.7 页面切换改为直接跳转
#     上游 MainPagerState.animateToPage 用 pagerState.scroll + animate 平滑滚动，
#     跨页跳转时会滚过中间页（从 Home 到 Settings 必经过 SuperUser），
#     换成 scrollToPage 瞬时跳转；NavHost 的滑动/淡入淡出转场一并去掉。
#     userScrollEnabled 已在 6.6 段设为 false，禁止手势滑屏切页。
ms = "app/src/main/java/" + new_path + "/ui/MainScreen.kt"
t = read(ms)
t = sub_text(t, """    var isNavigating by mutableStateOf(false)
        private set

    private var navJob: Job? = null

""", "", "MainScreen.kt: isNavigating / navJob 字段")
t = sub_text(t, """    fun animateToPage(targetIndex: Int) {
        if (targetIndex == selectedPage) return

        navJob?.cancel()

        selectedPage = targetIndex
        isNavigating = true

        navJob = coroutineScope.launch {
            val myJob = coroutineContext.job
            try {
                pagerState.scroll(MutatePriority.UserInput) {
                    val distance = abs(targetIndex - pagerState.currentPage).coerceAtLeast(2)
                    val duration = 100 * distance + 100
                    val layoutInfo = pagerState.layoutInfo
                    val pageSize = layoutInfo.pageSize + layoutInfo.pageSpacing
                    val currentDistanceInPages =
                        targetIndex - pagerState.currentPage - pagerState.currentPageOffsetFraction
                    val scrollPixels = currentDistanceInPages * pageSize

                    var previousValue = 0f
                    animate(
                        initialValue = 0f,
                        targetValue = scrollPixels,
                        animationSpec = tween(easing = EaseInOut, durationMillis = duration),
                    ) { currentValue, _ ->
                        previousValue += scrollBy(currentValue - previousValue)
                    }
                }

                if (pagerState.currentPage != targetIndex) {
                    pagerState.scrollToPage(targetIndex)
                }
            } finally {
                if (navJob == myJob) {
                    isNavigating = false
                    if (pagerState.currentPage != targetIndex) {
                        selectedPage = pagerState.currentPage
                    }
                }
            }
        }
    }

    fun syncPage() {
        if (!isNavigating && selectedPage != pagerState.currentPage) {
            selectedPage = pagerState.currentPage
        }
    }
""", """    fun animateToPage(targetIndex: Int) {
        if (targetIndex == selectedPage) return
        selectedPage = targetIndex
        coroutineScope.launch {
            pagerState.scrollToPage(targetIndex)
        }
    }

    fun syncPage() {
        if (selectedPage != pagerState.currentPage) {
            selectedPage = pagerState.currentPage
        }
    }
""", "MainScreen.kt: animateToPage / syncPage")
t = drop_imports(t, [
    "import androidx.compose.animation.core.EaseInOut\n",
    "import androidx.compose.animation.core.animate\n",
    "import androidx.compose.animation.core.tween\n",
    "import androidx.compose.foundation.MutatePriority\n",
    "import kotlin.math.abs\n",
    "import kotlinx.coroutines.Job\n",
    "import kotlinx.coroutines.job\n",
])
write(ms, t)

# ---- NavGraph.kt：去掉 NavHost 六个转场动画，页面进出直接切换 ----
ng = "app/src/main/java/" + new_path + "/ui/navigation/NavGraph.kt"
t = read(ng)
t, n = re.subn(
    r'            enterTransition = \{.*?\n            \}\n        \) \{',
    '        ) {',
    t, count=1, flags=re.S)
if n != 1:
    sys.exit("[!] NavGraph.kt: 未匹配到 NavHost 转场动画块，源码结构可能已变化")
t = drop_imports(t, [
    "import androidx.compose.animation.core.FastOutSlowInEasing\n",
    "import androidx.compose.animation.core.tween\n",
    "import androidx.compose.animation.fadeIn\n",
    "import androidx.compose.animation.fadeOut\n",
    "import androidx.compose.animation.slideInHorizontally\n",
    "import androidx.compose.animation.slideOutHorizontally\n",
])
write(ng, t)
print("[+] 页面切换改为直接跳转：pager 瞬时切页 / 去掉滑屏滚动动画与 NavHost 转场")

# --------------------------------------------------- 6.8 模糊效果默认关闭
#     和 check_update 一样是"多处默认值"问题：ThemeViewModel 只在打开主题页时
#     才创建，启动阶段真正生效的是 MainActivity.onCreate 里直接读 prefs 给全局
#     blurEnabled 赋值；Backdrop.kt 的全局初始值、ThemeState 的初始值也都要同步。
#     只改其中一处，会出现"开关显示关但仍有模糊"或首帧闪一下模糊。
#     开关本身保留，setBlurEnabled 写入 true 后照常生效。
sub("app/src/main/java/" + new_path + "/ui/MainActivity.kt",
    'blurEnabled = prefs.getBoolean("blur_enabled", true)',
    'blurEnabled = prefs.getBoolean("blur_enabled", false)')
sub("app/src/main/java/" + new_path + "/ui/theme/Backdrop.kt",
    "var blurEnabled by mutableStateOf(true)",
    "var blurEnabled by mutableStateOf(false)")
vm = "app/src/main/java/" + new_path + "/ui/page/theme/ThemeViewModel.kt"
sub(vm, "    val blurEnabled: Boolean = true,", "    val blurEnabled: Boolean = false,")
sub(vm, 'blurEnabled = settingsRepo.getBoolean("blur_enabled", true)',
    'blurEnabled = settingsRepo.getBoolean("blur_enabled", false)')
print("[+] 模糊效果默认关闭（MainActivity / Backdrop / ThemeState / ThemeViewModel 四处同步）")

# --------------------------------------------------- 6.9 语言仅留原版英文和简体中文
#     values/ 是默认英文，values-zh-rCN 是简体中文，其余 values-* 都是翻译包
#     （README 明确说翻译由 LLM 管理）。四处同步才算"仅留"：
#       1) arrays.xml 两个数组裁成 3 项，index 0 仍是"跟随系统"（不新增第三种
#          语言，只是清空语言覆盖的占位）；保留它的结构与上游一致，避免
#          SettingsViewModel 里对 languages_values 的索引逻辑出现错位；
#       2) 删掉其余翻译目录，只留 values（英文）/ values-night / values-zh-rCN，
#          系统语言为其他语言时回落英文；
#       3) res/xml/locales_config.xml 显式声明 en + zh-CN，关掉 AGP 自动生成，
#          否则系统设置里的"应用语言"列表与包内语言对不上；
#       4) Manifest 的 application 用 android:localeConfig 挂上这份配置。
arr = "app/src/main/res/values/arrays.xml"
arr_t = read(arr)

def trim_array(t, name, items, label):
    pat = re.compile(r'(<string-array name="%s">\n).*?(    </string-array>)' % re.escape(name), re.S)
    m = pat.search(t)
    if not m:
        sys.exit(f"[!] {label}: 找不到 string-array，源码结构可能已变化")
    old_items = re.findall(r'<item>(.*?)</item>', m.group(0))
    if len(old_items) != 26:
        sys.exit(f"[!] {label}: 上游语言项数为 {len(old_items)}（预期 26），请复核后再裁剪")
    body = "".join(f"        <item>{x}</item>\n" for x in items)
    return pat.sub(lambda _: m.group(1) + body + m.group(2), t, count=1)

arr_t = trim_array(arr_t, "languages",
                   ["@string/system_default", "English", "简体中文"],
                   "arrays.xml: languages")
arr_t = trim_array(arr_t, "languages_values",
                   ["default", "en", "zh-CN"],
                   "arrays.xml: languages_values")
write(arr, arr_t)

res_dir = rp("app/src/main/res")
keep_res = {"values", "values-night", "values-zh-rCN"}
removed = []
for d in sorted(res_dir.iterdir()):
    if d.is_dir() and d.name.startswith("values") and d.name not in keep_res:
        files = {f.name for f in d.iterdir()}
        if files != {"strings.xml"}:
            sys.exit(f"[!] {d.name}: 不只有 strings.xml（{sorted(files)}），拒绝删除")
        shutil.rmtree(d)
        removed.append(d.name)
if not removed:
    sys.exit("[!] 没有找到待删除的翻译目录，源码结构可能已变化")

sub("app/build.gradle.kts",
    "    androidResources {\n        generateLocaleConfig = true\n    }",
    "    androidResources {\n"
    "        // locales_config.xml provided explicitly: en + zh-CN only\n"
    "        generateLocaleConfig = false\n"
    "    }")
sub("app/src/main/AndroidManifest.xml",
    '        android:label="APatch"\n',
    '        android:label="APatch"\n        android:localeConfig="@xml/locales_config"\n')
rp("app/src/main/res/xml/locales_config.xml").write_text(
    '<?xml version="1.0" encoding="utf-8"?>\n'
    '<locale-config xmlns:android="http://schemas.android.com/apk/res/android">\n'
    '    <locale android:name="en"/>\n'
    '    <locale android:name="zh-CN"/>\n'
    '</locale-config>\n', encoding="utf-8")
print(f"[+] 语言仅留英文 / 简体中文：下拉 3 项（跟随系统 / English / 简体中文），移除 {len(removed)} 个翻译目录，localeConfig = en + zh-CN")

# --------------------------------------------------- 6.10 界面风格固定 Miuix
#     "固定"要锁四处：fromValue 兜底（旧 prefs 里残留 apatch 也不会切回去）、
#     LocalUiMode 默认值（首帧）、ThemeState/loadSettings（主题页状态）、
#     setUiMode（唯一写入口）；MainActivity 走 fromValue，已被兜底覆盖不用改。
#     "隐藏 APatch 选项"作用于两套主题页的下拉：只列 Miuix，选中项固定 0，
#     回调只写 Miuix.value，APatch 名称/摘要字符串在页面里彻底不再出现。
sub("app/src/main/java/" + new_path + "/ui/UiMode.kt",
    "            else -> APatch\n", "            else -> Miuix\n")
sub("app/src/main/java/" + new_path + "/ui/UiMode.kt",
    "staticCompositionLocalOf { UiMode.APatch }", "staticCompositionLocalOf { UiMode.Miuix }")

tvm_file = "app/src/main/java/" + new_path + "/ui/page/theme/ThemeViewModel.kt"
sub(tvm_file, "    val uiMode: String = UiMode.APatch.value,",
    "    val uiMode: String = UiMode.Miuix.value,")
sub(tvm_file, "        pageScale = settingsRepo.getPageScale()\n",
    "        pageScale = settingsRepo.getPageScale()\n"
    "        // UI style locked to Miuix: wipe any stale \"apatch\" preference\n"
    "        settingsRepo.setString(\"ui_mode\", UiMode.Miuix.value)\n")
sub(tvm_file,
    "                uiMode = UiMode.fromValue(settingsRepo.getString(\"ui_mode\", UiMode.APatch.value)).value,",
    "                uiMode = UiMode.Miuix.value,")
sub(tvm_file,
    "    fun setUiMode(mode: String) {\n"
    "        settingsRepo.setString(\"ui_mode\", mode)\n"
    "        _uiState.update { it.copy(uiMode = mode) }\n"
    "    }",
    "    fun setUiMode(mode: String) {\n"
    "        // UI style is locked to Miuix; the APatch option is hidden\n"
    "        settingsRepo.setString(\"ui_mode\", UiMode.Miuix.value)\n"
    "        _uiState.update { it.copy(uiMode = UiMode.Miuix.value) }\n"
    "    }")

# ---- ThemeScreenMiuix.kt：UI Mode 卡片只列 Miuix ----
f = "app/src/main/java/" + new_path + "/ui/page/theme/ThemeScreenMiuix.kt"
t = read(f)
t = sub_text(t, """            // UI Mode
            item {
                SmallTitle(stringResource(R.string.settings_ui_mode))
                Card(modifier = Modifier.padding(horizontal = 16.dp)) {
                    DropdownItem(
                        title = stringResource(R.string.settings_ui_mode),
                        summary = if (state.uiMode == UiMode.APatch.value) {
                            stringResource(R.string.settings_ui_mode_apatch_summary)
                        } else {
                            stringResource(R.string.settings_ui_mode_miuix_summary)
                        },
                        items = listOf(stringResource(R.string.settings_ui_name_miuix), stringResource(R.string.settings_ui_name_apatch)),
                        selectedIndex = if (state.uiMode == UiMode.APatch.value) 1 else 0,
                        icon = Icons.Rounded.Dashboard,
                        onSelectedIndexChange = { index ->
                            actions.onSetUiMode(if (index == 0) UiMode.Miuix.value else UiMode.APatch.value)
                        }
                    )
                }
            }
""", """            // UI Mode: locked to Miuix, APatch option hidden
            item {
                SmallTitle(stringResource(R.string.settings_ui_mode))
                Card(modifier = Modifier.padding(horizontal = 16.dp)) {
                    DropdownItem(
                        title = stringResource(R.string.settings_ui_mode),
                        summary = stringResource(R.string.settings_ui_mode_miuix_summary),
                        items = listOf(stringResource(R.string.settings_ui_name_miuix)),
                        selectedIndex = 0,
                        icon = Icons.Rounded.Dashboard,
                        onSelectedIndexChange = { actions.onSetUiMode(UiMode.Miuix.value) }
                    )
                }
            }
""", "ThemeScreenMiuix.kt: UI Mode 卡片")
write(f, t)

# ---- ThemeScreenAPatch.kt：uiModes 只留 Miuix，下拉锁定 ----
f = "app/src/main/java/" + new_path + "/ui/page/theme/ThemeScreenAPatch.kt"
t = read(f)
t = sub_text(t, """    val uiModes = listOf(
        stringResource(R.string.settings_ui_name_apatch),
        stringResource(R.string.settings_ui_name_miuix),
    )
""", """    // UI style locked to Miuix; APatch option hidden
    val uiModes = listOf(
        stringResource(R.string.settings_ui_name_miuix),
    )
""", "ThemeScreenAPatch.kt: uiModes")
t = sub_text(t, """                DropdownItemAPatch(
                    icon = Icons.Rounded.Dashboard,
                    title = stringResource(R.string.settings_ui_mode),
                    summary = if (state.uiMode == UiMode.APatch.value) {
                        stringResource(R.string.settings_ui_mode_apatch_summary)
                    } else {
                        stringResource(R.string.settings_ui_mode_miuix_summary)
                    },
                    items = uiModes,
                    selectedIndex = if (state.uiMode == UiMode.APatch.value) 0 else 1,
                    onSelectedIndexChange = {
                        actions.onSetUiMode(if (it == 0) UiMode.APatch.value else UiMode.Miuix.value)
                    },
                )
""", """                DropdownItemAPatch(
                    icon = Icons.Rounded.Dashboard,
                    title = stringResource(R.string.settings_ui_mode),
                    summary = stringResource(R.string.settings_ui_mode_miuix_summary),
                    items = uiModes,
                    selectedIndex = 0,
                    onSelectedIndexChange = {
                        actions.onSetUiMode(UiMode.Miuix.value)
                    },
                )
""", "ThemeScreenAPatch.kt: UI Mode 下拉")
write(f, t)
print("[+] 界面风格固定 Miuix（fromValue / LocalUiMode / ThemeState / loadSettings / setUiMode 全锁），两套主题页隐藏 APatch 选项")

# ------------------------------------------------------------------- 7. 校验
left = [p for p, t in text_files() if old_pkg in t or old_path in t]
if left:
    sys.exit("[!] 仍有旧包名残留:\n  " + "\n  ".join(os.path.relpath(p, root) for p in left))
assert f'namespace = "{new_pkg}"' in read("app/build.gradle.kts")
assert f'applicationId = "{new_pkg}"' in read("app/build.gradle.kts")
assert f'return "{fixed_name}"' in read("build.gradle.kts")
g = read("build.gradle.kts")
assert f'return {fixed_code}' in g
home = read("app/src/main/java/" + new_path + "/ui/page/home/HomeAPatch.kt")
assert 'subtitle = "v${managerVersion.first}' not in home
assert 'subtitle = "${managerVersion.first} (${managerVersion.second})"' in home
assert 'getGitCommitCount' not in g and 'managerVersionEpoch' not in g
rs = read("apd/build.rs")
assert f'String::from("{fixed_name}")' in rs and 'args(["describe", "--tags", "--always"])' not in rs
assert f'let version_code: u32 = {fixed_code};' in rs
assert 'rev-list' not in rs and 'get_version_epoch' not in rs and 'use std::process::Command' not in rs
assert 'git' not in rs and 'version.properties' not in rs
# 版本号一律不带小写 v 前缀（上游 git describe 的 v 前缀逻辑已整体移除）
for text in (g, rs, read("app/src/main/java/" + new_path + "/ui/page/settings/SettingsViewModel.kt")):
    assert 'v' + fixed_name not in text
assert 'trim_start_matches' not in rs
assert "downloadCompatKpatch" not in read("app/build.gradle.kts")
assert "0.10.4" not in read("app/src/main/assets/util_functions.sh")
assert "libkpatch.so" not in read("app/src/main/java/" + new_path + "/util/APatchCli.kt")
assert "libkpatch.so" not in read("app/src/main/java/" + new_path + "/ui/page/patch/utils/PatchEngine.kt")
assert 'settingsRepo.getBoolean("check_update", false)' in read("app/src/main/java/" + new_path + "/ui/page/settings/SettingsViewModel.kt")
h = read("app/src/main/java/" + new_path + "/ui/page/home/Home.kt")
assert 'initialValue = prefs.getBoolean("check_update", false)' in h
assert 'if (key == "check_update") value = p.getBoolean(key, false)' in h
assert "val checkUpdate: Boolean = false" in read("app/src/main/java/" + new_path + "/ui/page/settings/SettingsUiState.kt")
# 全仓库不允许再有任何以 true 为缺省值的 check_update 读取
assert not [p for p, t in text_files() if 'getBoolean("check_update", true)' in t or 'getBoolean(key, true)' in t]
for f in ["SettingsAPatch.kt", "SettingsMiuix.kt"]:
    t = read("app/src/main/java/" + new_path + "/ui/page/settings/" + f)
    for token in ["settings_app_language", "R.string.send_log", "home_dialog_uninstall_title", "showUninstallDialog"]:
        assert token not in t, f"{f}: 仍残留 {token}"
# 下拉组件 import 必须保留：SELinux 模式等设置项仍在用，删了会编译报 Unresolved reference
for _f, _imp in [
    ("SettingsAPatch.kt", f"import {new_pkg}.ui.component.settingsitem.DropdownItemAPatch"),
    ("SettingsMiuix.kt", f"import {new_pkg}.ui.component.settingsitem.DropdownItemMiuix as DropdownItem"),
]:
    assert _imp in read("app/src/main/java/" + new_path + "/ui/page/settings/" + _f), \
        f"{_f}: 缺少仍在使用中的 import {_imp}"
assert "SEND_LOG" not in read("app/src/main/java/" + new_path + "/ui/page/settings/SettingsUiState.kt")
assert "SettingDialogType.SEND_LOG" not in read("app/src/main/java/" + new_path + "/ui/page/settings/SettingsDialogs.kt")
# 主界面卸载入口不受影响，别误删
assert "showUninstallDialog" in read("app/src/main/java/" + new_path + "/ui/page/home/HomeAPatch.kt")
bb = read("app/src/main/java/" + new_path + "/ui/component/bottombar/BottomBar.kt")
assert "AModule(" not in bb and "Icons.Filled.Build" not in bb
assert "R.string.kpm" in bb and "SuperUser(" in bb
# 底栏图标统一：8 个槽位必须全是同一个图标，且只保留对应的那条图标 import
icon_slots = re.findall(r'^        (Icons\.[A-Za-z]+\.[A-Za-z]+),$', bb, re.M)
assert len(icon_slots) == 8 and set(icon_slots) == {bar_icon}, icon_slots
assert bar_icon_import in bb
assert not [l for l in bb.splitlines()
            if l.startswith("import androidx.compose.material.icons.")
            and l != "import androidx.compose.material.icons.Icons"
            and l + "\n" != bar_icon_import]
ms = read("app/src/main/java/" + new_path + "/ui/MainScreen.kt")
assert "BottomBarDestination.AModule" not in ms and "APModuleScreen" not in ms
assert "userScrollEnabled = false" in ms
hm = read("app/src/main/java/" + new_path + "/ui/page/home/HomeMiuix.kt")
assert "BottomBarDestination.AModule" not in hm and "onApmClick = { }" not in hm
assert "availablePages.indexOf(BottomBarDestination.SuperUser)" in hm
assert "suCount = uiState.suCount" in hm and "apmCount = uiState.apmCount" not in hm
hsc = read("app/src/main/java/" + new_path + "/ui/page/home/HomeStatsCardMiuix.kt")
assert "text = stringResource(R.string.su_title)" in hsc and "text = stringResource(R.string.apm)" not in hsc
assert "suCount: Int" in hsc and "text = suCount.toString()" in hsc
assert "apmCount" not in hsc
assert not [p for p, t in text_files() if "BottomBarDestination.AModule" in t]
assert "pagerState.scrollToPage(targetIndex)" in ms
assert "MutatePriority" not in ms and "EaseInOut" not in ms and "isNavigating" not in ms
assert "userScrollEnabled = false" in ms
ng = read("app/src/main/java/" + new_path + "/ui/navigation/NavGraph.kt")
assert "enterTransition" not in ng and "slideInHorizontally" not in ng and "fadeOut" not in ng
assert "NavHost(" in ng
assert '    "downloadKpimg",\n' not in read("app/build.gradle.kts")
assert 'blurEnabled = prefs.getBoolean("blur_enabled", false)' in read("app/src/main/java/" + new_path + "/ui/MainActivity.kt")
assert "var blurEnabled by mutableStateOf(false)" in read("app/src/main/java/" + new_path + "/ui/theme/Backdrop.kt")
tvm = read("app/src/main/java/" + new_path + "/ui/page/theme/ThemeViewModel.kt")
assert "val blurEnabled: Boolean = false" in tvm
assert 'blurEnabled = settingsRepo.getBoolean("blur_enabled", false)' in tvm
assert 'settingsRepo.setBoolean("blur_enabled", enabled)' in tvm
# 全仓库不允许再有任何以 true 为缺省值的 blur_enabled 读取
assert not [p for p, t in text_files() if 'getBoolean("blur_enabled", true)' in t]
# 底栏顺序（bb 为改写后的 BottomBar.kt）
assert "Icons.Filled.Home" not in bb and "Icons.Outlined.Home" not in bb
body = re.search(r'enum class BottomBarDestination\(.*?\{\n(.*?)\n\}', bb, re.S).group(1)
assert re.findall(r'^    (\w+)\($', body, re.M) == ["Home", "SuperUser", "KModule", "Settings"]
# 界面风格固定 Miuix：兜底、默认值、状态、写入口、两套主题页下拉全部锁死
um = read("app/src/main/java/" + new_path + "/ui/UiMode.kt")
assert "else -> Miuix" in um and "staticCompositionLocalOf { UiMode.Miuix }" in um
assert "val uiMode: String = UiMode.Miuix.value" in tvm
assert 'settingsRepo.setString("ui_mode", UiMode.Miuix.value)' in tvm
assert "uiMode = UiMode.Miuix.value," in tvm
assert "UiMode.APatch.value" not in tvm
for _f in ["ThemeScreenAPatch.kt", "ThemeScreenMiuix.kt"]:
    _t = read("app/src/main/java/" + new_path + "/ui/page/theme/" + _f)
    assert "settings_ui_name_apatch" not in _t and "settings_ui_mode_apatch_summary" not in _t, \
        f"{_f}: 仍残留 APatch 界面风格选项"
    assert "UiMode.APatch.value" not in _t and "selectedIndex = 0" in _t
# 语言仅留英文 / 简体中文：候选项、资源目录、localeConfig 三处同步
import xml.etree.ElementTree as ET
ar = ET.fromstring(read("app/src/main/res/values/arrays.xml"))
arrays = {e.get("name"): [i.text for i in e] for e in ar}
assert arrays["languages"] == ["@string/system_default", "English", "简体中文"]
assert arrays["languages_values"] == ["default", "en", "zh-CN"]
res_dirs = {d.name for d in rp("app/src/main/res").iterdir()
            if d.is_dir() and d.name.startswith("values")}
assert res_dirs == {"values", "values-night", "values-zh-rCN"}, res_dirs
assert "generateLocaleConfig = false" in read("app/build.gradle.kts")
assert 'android:localeConfig="@xml/locales_config"' in read("app/src/main/AndroidManifest.xml")
lc = read("app/src/main/res/xml/locales_config.xml")
assert 'android:name="en"' in lc and 'android:name="zh-CN"' in lc
print(f"[✓] 改写完成：{new_pkg} / {fixed_name} ({fixed_code}) / KP {kp_ver} / 无旧版兼容 / 检查更新默认关闭 / 底栏图标统一 {bar_icon} / 底栏 主页-超级用户-内核模块-设置 / 语言仅留英文与简体中文 / 界面风格固定 Miuix / kpimg 信任表待改写")
PY

# ------------------------------------------- 8. 修补 kpimg 的信任管理器表
# 0.14.0 的 kpimg 是 KernelPatch release 里现成的二进制，不需要从源码编译。
# 内核 userd.c 里硬编码 trusted_managers[]：
#   struct { const char package[64]; const uint8_t digest[32]; };   // 每项 96 字节
#   { "me.bmax.apatch", 官方签名证书 DER 的 SHA-256 }
# 内核按表内包名在 /data/app 找 APK，在内核态解析 v2 签名块取证书做 SHA-256 比对，
# 不匹配就不给 trusted_manager_uid，supercall 门禁直接拒绝 —— 这才是丢 root 的原因。
# 所以这里只做字节替换：包名槽写 com.mi.apatch，摘要槽写自己 keystore 的证书摘要。
SIGN_DIR="${RUNNER_TEMP:-$ROOT/.ci-signing}"
mkdir -p "$SIGN_DIR"
KEYSTORE="$SIGN_DIR/apatch-ci.jks"
STORE_PASS="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
KEY_ALIAS="apatch"
echo "[*] 生成本轮签名密钥（口令随机，无需任何 Secret / 仓库文件）..."
keytool -genkeypair -alias "$KEY_ALIAS" -keyalg RSA -keysize 2048 -validity 10000 \
    -keystore "$KEYSTORE" -storepass "$STORE_PASS" -keypass "$STORE_PASS" \
    -dname "CN=APatch CI, O=APatch, C=CN" >/dev/null 2>&1
[ -f "$KEYSTORE" ] || { echo "[!] keystore 生成失败" >&2; exit 1; }

KPIMG="$ROOT/app/src/main/assets/kpimg"
KP_URL="https://github.com/bmax121/KernelPatch/releases/download/${REQUIRE_KP_VERSION}/kpimg-android"
echo "[*] 拉取官方预编译 kpimg：${KP_URL}"
curl -fsSL --retry 3 --connect-timeout 20 -o "$KPIMG" "$KP_URL" || {
    echo "[!] kpimg 下载失败，停止构建" >&2
    exit 1
}
# 内核比对的是 APK 签名块里 X.509 certificate 的 DER，取其 SHA-256
CERT_SHA256="$(keytool -exportcert -rfc -alias "$KEY_ALIAS" -keystore "$KEYSTORE" \
    -storepass "$STORE_PASS" 2>/dev/null | openssl x509 -outform DER | sha256sum | cut -d' ' -f1)"
[ "${#CERT_SHA256}" -eq 64 ] || { echo "[!] 无法从 keystore 计算证书摘要" >&2; exit 1; }

python3 - "$KPIMG" "$NEW_PKG" "$CERT_SHA256" <<'PY'
import sys
p, pkg, hexd = sys.argv[1], sys.argv[2], sys.argv[3]
d = bytearray(open(p, "rb").read())
OFFICIAL = bytes.fromhex(
    "d71dadc0ca07bdf594383bfb2a445134a07339f12a27044a1b326981acf5f319")
hits = [i for i in range(len(d)) if d.startswith(b"me.bmax.apatch", i)]
if len(hits) != 1:
    sys.exit(f"[!] kpimg 中 me.bmax.apatch 出现 {len(hits)} 次（期望 1 次），布局可能已变化")
off = hits[0]
if bytes(d[off + 64: off + 96]) != OFFICIAL:
    sys.exit("[!] 包名后 64 字节处不是官方证书摘要，kpimg 信任表布局与预期不符，停止构建")
name = pkg.encode()
if len(name) > 63:
    sys.exit("[!] 包名过长，package[64] 放不下")
entry = name + b"\0" * (64 - len(name)) + bytes.fromhex(hexd)
assert len(entry) == 96
d[off:off + 96] = entry
open(p, "wb").write(d)
print(f"[+] kpimg 信任表已改写：{pkg} / 证书摘要 {hexd[:16]}…（共 96 字节）")
PY
touch "$KPIMG"

# ------------------------------------------------------- 9. Gradle 环境 & 编译
python3 - <<'PY'
import pathlib, os
p = pathlib.Path(os.environ["ROOT"], "gradle.properties")
keys = ("org.gradle.parallel=", "org.gradle.vfs.watch=", "org.gradle.jvmargs=",
        "android.native.buildOutput=", "org.gradle.configuration-cache=")
lines = [l for l in p.read_text(encoding="utf-8").splitlines()
         if not l.startswith(keys)]
lines += ["org.gradle.parallel=true", "org.gradle.vfs.watch=true",
          "org.gradle.jvmargs=-Xmx2048m -Dfile.encoding=UTF-8",
          "android.native.buildOutput=verbose"]
p.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY

echo "[*] 只编译正式版（Release）..."
chmod +x gradlew
./gradlew clean assembleRelease

# ----------------------------------------------- 10. 用第 8 段生成的同一密钥签名
# 必须与写进 kpimg 的证书摘要来自同一把钥匙，否则内核不认这个管理器。
# 只签 v2（复用仓库自带脚本），内核要求恰好一个有效 v2 块，拒绝 v1/v3/v3.1。
: "${ANDROID_HOME:?需要 ANDROID_HOME（CI 里 setup-android 会自动设置）}"
export KEYSTORE_FILE="$KEYSTORE"
export KEY_STORE_PASSWORD="$STORE_PASS"
export KEY_ALIAS="$KEY_ALIAS"
export KEY_PASSWORD="$STORE_PASS"
export BUILD_TOOLS_VERSION="$(ls "$ANDROID_HOME/build-tools" 2>/dev/null | tail -n 1)"
[ -n "$BUILD_TOOLS_VERSION" ] || { echo "[!] 未找到 build-tools，无法签名" >&2; exit 1; }

echo "[*] 用本轮生成的密钥签名（v2-only）..."
SIGNED="$(bash .github/scripts/sign_v2_only.sh app/build/outputs/apk/release | tail -n 1)"
if [ -z "$SIGNED" ] || [ ! -f "$SIGNED" ]; then
    echo "[!] 签名失败" >&2; exit 1
fi
# 只留最终正式包，名字干净一点
FINAL="app/build/outputs/apk/release/APatch_${FIXED_VERSION_NAME}_${REQUIRE_KP_VERSION}_release.apk"
mv "$SIGNED" "$FINAL"
find app/build/outputs/apk -name '*.apk' ! -name "$(basename "$FINAL")" -delete
echo "[✓] 完成，正式版产物：$FINAL"
