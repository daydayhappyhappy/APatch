#!/usr/bin/env bash
# =============================================================================
# APatch 云编译脚本，只做三件事：
#   1. 包名 me.bmax.apatch -> com.mi.apatch
#      （namespace + applicationId + Java/AIDL 目录 + Manifest + proguard +
#       JNI FindClass 斜杠路径 + Rust DEFAULT_PACKAGE 全量同步）
#   2. 取 git 哈希的那个版本值固定为 7758258
#      （Gradle versionName + apd VERSION_NAME；其余版本逻辑一律不动）
#   3. 只编译 KernelPatch 最新版（0.14.0），去掉旧版兼容：
#      downloadCompatKpatch（0.10.7 kpatch）、util_functions.sh 写死的
#      0.10.4/164、libkpatch.so 及 su 回退链
#
# 用法：  bash cloud-build.sh [源码根目录]      （默认当前目录 / $GITHUB_WORKSPACE）
# 环境变量：
#   NEW_PKG             新包名，默认 com.mi.apatch
#   FIXED_VERSION_NAME  固定版本名，默认 7758258
#   REQUIRE_KP_VERSION  期望的内核补丁版本，默认 0.14.0
#   SKIP_BUILD=1        只改写源码不执行 Gradle（本地验证用）
# =============================================================================
set -euo pipefail

ROOT="${1:-${GITHUB_WORKSPACE:-$(pwd)}}"
ROOT="$(cd "$ROOT" && pwd)"
export ROOT
export NEW_PKG="${NEW_PKG:-com.mi.apatch}"
export FIXED_VERSION_NAME="${FIXED_VERSION_NAME:-7758258}"
export REQUIRE_KP_VERSION="${REQUIRE_KP_VERSION:-0.14.0}"
export SKIP_BUILD="${SKIP_BUILD:-0}"

cd "$ROOT"
# 脚本位于仓库内时，全量文本扫描必须跳过自身，否则会覆盖正在执行的脚本文件
export SELF_SCRIPT="$(realpath "$0")"
echo "[*] 源码: $ROOT"
echo "[*] 包名: $NEW_PKG | 固定版本名: $FIXED_VERSION_NAME | KernelPatch: $REQUIRE_KP_VERSION（仅最新 / 无旧版兼容）"

python3 - <<'PY'
import os, re, shutil, pathlib, sys

root = os.environ["ROOT"]
self_script = os.path.abspath(os.environ.get("SELF_SCRIPT", ""))
new_pkg = os.environ["NEW_PKG"]
fixed_name = os.environ["FIXED_VERSION_NAME"]
require_kp = os.environ["REQUIRE_KP_VERSION"]
remove_legacy = True
old_pkg, old_path = "me.bmax.apatch", "me/bmax/apatch"
new_path = new_pkg.replace(".", "/")

def rp(p):  return pathlib.Path(root, p)
def read(p): return rp(p).read_text(encoding="utf-8")
def write(p, s): rp(p).write_text(s, encoding="utf-8")

def sub(p, old, new, required=True):
    """精确替换；required=True 时匹配不到直接报错，避免上游代码变动后静默失效"""
    t = read(p)
    if old not in t:
        if required:
            sys.exit(f"[!] {p}: 未匹配到预期片段，源码结构可能已变化:\n{old[:400]}")
        return False
    write(p, t.replace(old, new, 1))
    return True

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

# ------------------------------------- 4. 固定取哈希的那个版本值为 7758258
# 4.1 根 build.gradle.kts：getGitDescribe()（versionName）不再取 git 短哈希
sub("build.gradle.kts",
    'fun getGitDescribe(): String {\n    return exec("git rev-parse --verify --short HEAD").trim()\n}',
    'fun getGitDescribe(): String {\n'
    '    // Fixed version name, no longer derived from the git commit hash\n'
    f'    return "{fixed_name}"\n'
    '}')
# getVersionCode()（epoch + git commit count）与 getBranch() 保持项目原样，不动

# 4.2 apd/build.rs：VERSION_NAME 不再取 git describe；VERSION_CODE 保持原样
sub("apd/build.rs",
    '    let version_name = String::from_utf8(\n'
    '        Command::new("git")\n'
    '            .args(["describe", "--tags", "--always"])\n'
    '            .output()?\n'
    '            .stdout,\n'
    '    )\n'
    '    .map_err(|_| std::io::Error::other("Failed to read git describe stdout"))?;\n'
    '    let version_name = version_name.trim_start_matches(\'v\').to_string();',
    '    // Fixed version name (was: git describe --tags --always)\n'
    f'    let version_name = String::from("{fixed_name}");')

# --------------------------------------------------- 5. 去掉旧版兼容
if remove_legacy:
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

# ------------------------------------------------------------------- 6. 校验
left = [p for p, t in text_files() if old_pkg in t or old_path in t]
if left:
    sys.exit("[!] 仍有旧包名残留:\n  " + "\n  ".join(os.path.relpath(p, root) for p in left))
assert f'namespace = "{new_pkg}"' in read("app/build.gradle.kts")
assert f'applicationId = "{new_pkg}"' in read("app/build.gradle.kts")
assert f'return "{fixed_name}"' in read("build.gradle.kts")
rs = read("apd/build.rs")
assert f'String::from("{fixed_name}")' in rs and 'args(["describe", "--tags", "--always"])' not in rs
assert "downloadCompatKpatch" not in read("app/build.gradle.kts")
assert "0.10.4" not in read("app/src/main/assets/util_functions.sh")
assert "libkpatch.so" not in read("app/src/main/java/" + new_path + "/util/APatchCli.kt")
assert "libkpatch.so" not in read("app/src/main/java/" + new_path + "/ui/page/patch/utils/PatchEngine.kt")
print(f"[✓] 改写完成：{new_pkg} / {fixed_name} / KP {kp_ver} / 无旧版兼容")
PY

if [ "$SKIP_BUILD" = "1" ]; then
    echo "[*] SKIP_BUILD=1，跳过 Gradle 编译"
    exit 0
fi

# ------------------------------------------------------- 7. Gradle 环境 & 编译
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

# ----------------------------------------------- 8. 每次自动生成签名密钥并签名
# 无需任何 Secret：用 keytool 现场生成一次性 keystore，只签 v2（复用仓库自带脚本）
: "${ANDROID_HOME:?需要 ANDROID_HOME（CI 里 setup-android 会自动设置）}"
SIGN_DIR="${RUNNER_TEMP:-$ROOT/.ci-signing}"
mkdir -p "$SIGN_DIR"
STORE_PASS="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
export KEYSTORE_FILE="$SIGN_DIR/apatch-ci.jks"
export KEY_STORE_PASSWORD="$STORE_PASS"
export KEY_ALIAS="apatch"
export KEY_PASSWORD="$STORE_PASS"
export BUILD_TOOLS_VERSION="$(ls "$ANDROID_HOME/build-tools" 2>/dev/null | tail -n 1)"
[ -n "$BUILD_TOOLS_VERSION" ] || { echo "[!] 未找到 build-tools，无法签名" >&2; exit 1; }

echo "[*] 生成临时签名密钥并签名（每次不同，无需配置 Secret）..."
keytool -genkeypair -alias "$KEY_ALIAS" -keyalg RSA -keysize 2048 -validity 10000 \
    -keystore "$KEYSTORE_FILE" -storepass "$STORE_PASS" -keypass "$STORE_PASS" \
    -dname "CN=APatch CI, O=APatch, C=CN" >/dev/null 2>&1
SIGNED="$(bash .github/scripts/sign_v2_only.sh app/build/outputs/apk/release | tail -n 1)"
if [ -z "$SIGNED" ] || [ ! -f "$SIGNED" ]; then
    echo "[!] 签名失败" >&2; exit 1
fi
# 只留最终正式包，名字干净一点
FINAL="app/build/outputs/apk/release/APatch_${FIXED_VERSION_NAME}_${REQUIRE_KP_VERSION}_release.apk"
mv "$SIGNED" "$FINAL"
find app/build/outputs/apk -name '*.apk' ! -name "$(basename "$FINAL")" -delete
echo "[✓] 完成，正式版产物：$FINAL"
