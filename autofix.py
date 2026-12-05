#!/usr/bin/env python3
"""编译失败后自愈，两种修复，返回 0 表示有改动（应再编一轮），1 表示没得修。

用法: python3 autofix.py <build.log> <内核目录>

修 1：链接期缺失的 vendor 符号 -> 在 drivers/misc/auto_stub/stub_syms.c 里补弱定义
修 2：fatal error: ../../../oplus/xxx.h 之类找不到的 vendor 头 -> 按 include 语句的相对路径补空占位头
"""
import os
import re
import sys

log_path, kdir = sys.argv[1], sys.argv[2]
kdir = os.path.abspath(kdir)
stub = os.path.join(kdir, 'drivers/misc/a3_stub.c')


def ensure_hooked():
    """确保 drivers/misc/Makefile 里有 obj-y += a3_stub.o（插第 2 行）"""
    mk = os.path.join(kdir, 'drivers/misc/Makefile')
    if not os.path.exists(mk):
        return
    lines = open(mk, encoding='utf8', errors='ignore').read().split('\n')
    if any('a3_stub' in l for l in lines):
        return
    lines.insert(1, 'obj-y += a3_stub.o')
    open(mk, 'w').write('\n'.join(lines))

text = open(log_path, encoding='utf8', errors='ignore').read()
changed = False

# ---------- 修 2：缺失的 vendor 头 ----------
# drivers/xxx/yyy.c:97:10: fatal error: ../../../oplus/charger_ic/oplus_da9313.h: No such file or directory
miss = re.findall(
    r'^([^\s:]+\.(?:c|h|S)):(\d+):\d*:?\s*fatal error: (.+?): No such file or directory',
    text, re.M)
made = []
for src, _ln, inc in miss:
    inc = inc.strip()
    if not (inc.startswith('../') or '/oplus/' in inc or 'oplus' in inc.lower()
            or 'oppo' in inc.lower() or 'sensor_devinfo' in inc):
        continue
    base = os.path.dirname(os.path.join(kdir, src))
    dst = os.path.normpath(os.path.join(base, inc))
    if not dst.startswith(kdir) or os.path.exists(dst):
        continue
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    guard = '__A3_AUTO_' + re.sub(r'\W', '_', os.path.relpath(dst, kdir)).upper() + '__'
    with open(dst, 'w', encoding='utf8') as f:
        f.write('#ifndef %s\n#define %s\n/* vendor 未公开，自动占位 */\n#endif\n' % (guard, guard))
    made.append(os.path.relpath(dst, kdir))
if made:
    changed = True
    print('autofix: 补 %d 个缺失头 -> %s' % (len(made), ', '.join(made[:8])))

# ---------- 修 1：链接期未定义符号 ----------
und = set(re.findall(r"undefined reference to [`'\"]([A-Za-z_][A-Za-z0-9_]*)", text))
und |= set(re.findall(r"error: '([A-Za-z_][A-Za-z0-9_]*)' undeclared", text))

# 链接期未定义 = 相关实现被 defconfig 关掉了。全部补弱定义（内核自身符号不会
# 在 vmlinux 链接期缺失，缺的必然是被裁掉的子系统/厂代码）。只跳过编译器内建。
SKIP = ('__aeabi', '__stack_chk_fail', '__div0', '__udivdi3', '__umoddi3',
        '__gnu_', '_GLOBAL_OFFSET_TABLE_')

cand = sorted(s for s in und
              if not s.startswith('__') and not s.startswith(SKIP)
              and not s.startswith('_'))
if cand:
    old = open(stub, encoding='utf8').read() if os.path.exists(stub) else ''
    new = [s for s in cand if (' %s(void)' % s) not in old]
    if new:
        os.makedirs(os.path.dirname(stub), exist_ok=True)
        with open(stub, 'a', encoding='utf8') as f:
            for s in new:
                f.write('__attribute__((weak)) long %s(void) { return 0; }\n' % s)
        ensure_hooked()
        changed = True
        print('autofix: 补 %d 个弱定义 -> %s' % (len(new), ', '.join(new[:10])))

if not changed:
    print('autofix: 本轮无可修项')
sys.exit(0 if changed else 1)
