#!/usr/bin/env bash
# =============================================================================
# APatch 云编译脚本，只做以下五件事：
#   1. 包名 me.bmax.apatch -> com.mi.apatch
#      （namespace + applicationId + Java/AIDL 目录 + Manifest + proguard +
#       JNI FindClass 斜杠路径 + Rust DEFAULT_PACKAGE 全量同步）
#   2. 版本号固定：versionCode = 1，versionName = 1.0
#      （Gradle getVersionCode/getGitDescribe 与 apd VERSION_CODE/VERSION_NAME
#       全部写死，不依赖 git 哈希 / commit 数 / version.properties epoch，且无 v 前缀）
#   3. 只编译 KernelPatch 最新版（0.14.0），去掉旧版兼容：
#      downloadCompatKpatch（0.10.7 kpatch）、util_functions.sh 写死的
#      0.10.4/164、libkpatch.so 及 su 回退链
#   4. 检查更新默认关闭（设置页开关保留，用户可手动打开）
#   5. 让内核认这个改了包名的管理器（否则修补 boot 后拿不到 ROOT）：
#      直接拉 KernelPatch release 里现成的 kpimg-android，无需编译源码，对其
#      硬编码的 trusted_managers[] 做 96 字节替换：包名 -> com.mi.apatch，
#      证书摘要 -> 本轮生成的 keystore 的 X.509 DER SHA-256。密钥现场生成、
#      无需任何 Secret/仓库文件；APK 与 kpimg 用同一把钥匙即自洽。
#      代价：每轮编译都要重新修补并刷入 boot，且不能覆盖安装旧包。
#
# 用法：  bash cloud-build.sh [源码根目录]      （默认当前目录 / $GITHUB_WORKSPACE）
# 环境变量：
#   NEW_PKG             新包名，默认 com.mi.apatch
#   FIXED_VERSION_NAME  固定版本名，默认 1.0
#   FIXED_VERSION_CODE  固定版本码，默认 1
#   REQUIRE_KP_VERSION  期望的内核补丁版本，默认 0.14.0
# =============================================================================
set -euo pipefail

ROOT="${1:-${GITHUB_WORKSPACE:-$(pwd)}}"
ROOT="$(cd "$ROOT" && pwd)"
export ROOT
export NEW_PKG="${NEW_PKG:-com.mi.apatch}"
export FIXED_VERSION_NAME="${FIXED_VERSION_NAME:-1.0}"
export FIXED_VERSION_CODE="${FIXED_VERSION_CODE:-1}"
export REQUIRE_KP_VERSION="${REQUIRE_KP_VERSION:-0.14.0}"

# 脚本位于仓库内时，全量文本扫描必须跳过自身，否则会覆盖正在执行的脚本文件
# 必须在 cd 之前按原工作目录解析，避免相对路径失效
export SELF_SCRIPT="$(realpath "$0")"
cd "$ROOT"
echo "[*] 源码: $ROOT"
echo "[*] 包名: $NEW_PKG | 版本: $FIXED_VERSION_NAME ($FIXED_VERSION_CODE) | KernelPatch: $REQUIRE_KP_VERSION（仅最新 / 无旧版兼容）"

python3 - <<'PY'
import os, re, shutil, pathlib, sys

root = os.environ["ROOT"]
self_script = os.path.abspath(os.environ.get("SELF_SCRIPT", ""))
new_pkg = os.environ["NEW_PKG"]
fixed_name = os.environ["FIXED_VERSION_NAME"]
fixed_code = os.environ["FIXED_VERSION_CODE"]
require_kp = os.environ["REQUIRE_KP_VERSION"]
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
#      只翻默认值，设置页开关本身保留，用户随时可手动打开
vm = "app/src/main/java/" + new_path + "/ui/page/settings/SettingsViewModel.kt"
if not rp(vm).exists():
    sys.exit(f"[!] 缺少 {vm}，无法修改检查更新默认值")
t = read(vm)
old = 'checkUpdate = settingsRepo.getBoolean("check_update", true),'
if old not in t:
    sys.exit("[!] SettingsViewModel.kt: 检查更新默认值定位失败")
write(vm, t.replace(old, 'checkUpdate = settingsRepo.getBoolean("check_update", false),', 1))
print("[+] 检查更新默认关闭")

# ------------------------------------------------------------------- 7. 校验
left = [p for p, t in text_files() if old_pkg in t or old_path in t]
if left:
    sys.exit("[!] 仍有旧包名残留:\n  " + "\n  ".join(os.path.relpath(p, root) for p in left))
assert f'namespace = "{new_pkg}"' in read("app/build.gradle.kts")
assert f'applicationId = "{new_pkg}"' in read("app/build.gradle.kts")
assert f'return "{fixed_name}"' in read("build.gradle.kts")
g = read("build.gradle.kts")
assert f'return {fixed_code}' in g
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
assert '    "downloadKpimg",\n' not in read("app/build.gradle.kts")
print(f"[✓] 改写完成：{new_pkg} / {fixed_name} ({fixed_code}) / KP {kp_ver} / 无旧版兼容 / 检查更新默认关闭 / kpimg 信任表待改写")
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
