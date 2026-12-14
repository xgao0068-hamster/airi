#!/bin/zsh
# renderer.sh 的素材根（PRO-713 第 0 批留的口子 NATSUME_ASSETS_ROOT）：
#   - 替代素材根下有 组装清单.json、入口却缺：要失败，说缺少桌宠素材和替代根下的路径；不能去调 装机.sh 夏目素材
#     （它只管默认素材根，调了会拿默认根的结果当替代根的结果，缺素材照样「渲染器 好了」；12-13 黑盒在 MBPM1 上发现）。
#   - 替代根下没有 组装清单.json、入口也缺：照旧报缺少桌宠素材。
#   - 替代根下入口在（有无 组装清单.json 都一样）：不调 装机.sh，直接往下走到 cargo。
#   - 替代根 + NATSUME_PACK_SOURCE + 交付登记：入口缺时从源文件恢复（SHA256 对得上），对不上就停，都不调 装机.sh。
#   - 不设 NATSUME_ASSETS_ROOT（默认素材根）：有 组装清单.json 照旧调 装机.sh 夏目素材，失败就停，通过就往下走到 cargo。
# 全在临时目录里：脚本和假配置、假 Cargo.toml、装机.sh 桩、cargo 桩；不编译、不联网。
# 「过了素材检查」靠 cargo 桩证明：桩放在隔离 HOME 的 .cargo/bin（产品脚本把它放在 PATH 最前面，Homebrew 的 Rust 路径排在后面），
# 被调到就在 $HOME/cargo调用 记一行参数并失败；用例断言这一行在，不靠「没报某某错」推断（12-13 黑盒：在 # 1. Rust 前加 fail，旧断言照过）。
# 用法：zsh Hammerspoon-界面设计/renderer_spec.sh
set -u
HERE=${0:A:h}
T=$(mktemp -d); T=${T:A}
trap 'rm -rf "$T"' EXIT
export HOME=$T/home
mkdir -p "$HOME"
pass=0 fail=0
ok() { if eval "$2"; then print "  ✓ $1"; (( ++pass )); else print "  ✗ $1"; (( ++fail )); return 1; fi }

R=$T/root
A=$R/Hammerspoon-界面设计
REL=美术工作区/outputs/桌面骨骼包/0.0.1/宿主入口.local.json
mkdir -p "$A/hammerspoon/plugins/natsume" "$A/engine/renderer" "$A/语音助手"
cp "$HERE/renderer.sh" "$A/"
print "  modulePack = \"$REL\",   -- 相对 语音助手/" > "$A/hammerspoon/plugins/natsume/natsume.lua"
: > "$A/engine/renderer/Cargo.toml"
# 装机.sh 桩：记下被调用和参数；退出码由 STUB_EXIT 定（默认 0，像「默认素材根校验通过」）
print '#!/bin/zsh\nprint -r -- "$*" >> "$HOME/装机调用"\nexit ${STUB_EXIT:-0}' > "$R/装机.sh"
chmod +x "$R/装机.sh"

# cargo 桩：放在 $HOME/.cargo/bin（脚本 PATH 的第一项，真 cargo 排在它后面够不着）；记下调用和参数，然后失败，不编译、不装 Rust
mkdir -p "$HOME/.cargo/bin"
cat > "$HOME/.cargo/bin/cargo" <<'STUB'
#!/bin/sh
echo "$*" >> "$HOME/cargo调用"
exit 1
STUB
chmod +x "$HOME/.cargo/bin/cargo"
run() { rm -f "$HOME/装机调用" "$HOME/cargo调用"; out=$(cd "$T" && env -u NATSUME_PACK_SOURCE "$@" zsh "$A/renderer.sh" 2>&1); rc=$? }
tail1() { print -r -- "$out" | tail -1 }

ALT=$T/替代素材根
ALTDIR=$ALT/${REL:h}
mkdir -p "$ALTDIR"
print '{}' > "$ALTDIR/组装清单.json"        # 替代根有组装清单、入口缺

print "替代素材根：有 组装清单.json、入口缺"
run NATSUME_ASSETS_ROOT="$ALT"
ok "退出 1" '(( rc == 1 ))'
ok "最后一行：渲染器 没编成 缺少桌宠素材，路径是替代根下的入口" '[[ $(tail1) == "渲染器 没编成 缺少桌宠素材 $ALT/$REL"* ]]'
ok "没有去调 装机.sh（它只管默认素材根）" '[[ ! -e $HOME/装机调用 ]]'
ok "没走到 Rust 那一步（cargo 桩没被调）" '[[ ! -e $HOME/cargo调用 ]]'

print "替代素材根：入口在、没有 组装清单.json"
rm "$ALTDIR/组装清单.json"; print 'pack' > "$ALT/$REL"
run NATSUME_ASSETS_ROOT="$ALT"
ok "走到了 Rust 那一步：cargo 桩被调了一次，参数是 build --release" '[[ $(cat "$HOME/cargo调用" 2>/dev/null) == "build --release --manifest-path "* && $(wc -l < "$HOME/cargo调用") -eq 1 ]]'
ok "桩 cargo 失败，最后一行：渲染器 没编成 cargo build 出错" '(( rc == 1 )) && [[ $(tail1) == "渲染器 没编成 cargo build 出错"* ]]'
ok "没有去调 装机.sh" '[[ ! -e $HOME/装机调用 ]]'

print "替代素材根：有 组装清单.json、入口也在"
print '{}' > "$ALTDIR/组装清单.json"
run NATSUME_ASSETS_ROOT="$ALT"
ok "没有去调 装机.sh（入口直接核对）" '[[ ! -e $HOME/装机调用 ]]'
ok "走到了 Rust 那一步：cargo 桩恰好被调 1 次（记录恰好 1 行）" '[[ -f $HOME/cargo调用 && $(wc -l < "$HOME/cargo调用") -eq 1 ]]'
ok "最后一行：渲染器 没编成 cargo build 出错" '(( rc == 1 )) && [[ $(tail1) == "渲染器 没编成 cargo build 出错"* ]]'

print "替代素材根：有 组装清单.json、入口缺，NATSUME_PACK_SOURCE 给了源文件和交付登记"
rm -f "$ALT/$REL"
print 'pack-from-source' > "$T/源包"
sha=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$T/源包")
print "{\"SHA256\": {\"${REL:t}\": \"$sha\"}}" > "$ALTDIR/交付登记.json"
run NATSUME_ASSETS_ROOT="$ALT" NATSUME_PACK_SOURCE="$T/源包"
ok "恢复了入口文件，内容和源文件一致" '[[ $(cat "$ALT/$REL" 2>/dev/null) == "pack-from-source" ]]'
ok "输出「进度 桌宠素材已核对并恢复」" '[[ $out == *"进度 桌宠素材已核对并恢复"* ]]'
ok "没有去调 装机.sh" '[[ ! -e $HOME/装机调用 ]]'
ok "恢复后走到了 Rust 那一步（cargo 桩被调）" '[[ -s $HOME/cargo调用 ]]'
print "替代素材根：交付登记的 SHA256 对不上"
rm -f "$ALT/$REL"
print "{\"SHA256\": {\"${REL:t}\": \"0000\"}}" > "$ALTDIR/交付登记.json"
run NATSUME_ASSETS_ROOT="$ALT" NATSUME_PACK_SOURCE="$T/源包"
ok "退出 1，最后一行：渲染器 没编成 无法恢复桌宠素材 <替代根下的入口>" '(( rc == 1 )) && [[ $(tail1) == "渲染器 没编成 无法恢复桌宠素材 $ALT/$REL"* ]]'
ok "没恢复出入口文件，也没走到 Rust" '[[ ! -e $ALT/$REL && ! -e $HOME/cargo调用 ]]'
ok "没有去调 装机.sh（装机调用 0 次：记录不存在或为空）" '[[ ! -s $HOME/装机调用 ]]'

print "替代素材根：什么都没有"
rm -rf "$ALT"; mkdir -p "$ALT"
run NATSUME_ASSETS_ROOT="$ALT"
ok "退出 1" '(( rc == 1 ))'
ok "报缺少桌宠素材和替代根下的路径" '[[ $(tail1) == "渲染器 没编成 缺少桌宠素材 $ALT/$REL"* ]]'
ok "没走到 Rust 那一步（cargo 调用 0 次：记录不存在或为空）" '[[ ! -s $HOME/cargo调用 ]]'
ok "没有去调 装机.sh" '[[ ! -s $HOME/装机调用 ]]'

print "素材根未配置时停止"
run STUB_EXIT=1
ok "退出 1" '(( rc == 1 ))'
ok "明确提示设置绝对素材路径" '[[ $(tail1) == *zhimo.assetsRoot* ]]'
ok "没走到 Rust 那一步" '[[ ! -e $HOME/cargo调用 ]]'

print "\n$pass 过，$fail 失败"
(( fail == 0 ))
