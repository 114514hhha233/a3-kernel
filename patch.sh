#!/bin/bash
# 把 OPPO 公开的 mt6771 内核树改成"能编、且认 A3 屏"的样子
# 用法: bash patch.sh <内核源码目录>
set -e
K="${1:?用法: bash patch.sh <内核目录>}"
K="$(cd "$K" && pwd)"
cd "$K"
echo "内核树: $K"

echo "===== 1. 悬空软链 -> 仓库内真实桩（目录给 built-in.o，源文件给空文件）====="
python3 - "$K" <<'PY'
import os, sys
root = os.path.realpath(sys.argv[1])
os.chdir(root)
SRCEXT = ('.c', '.h', '.S', '.s', '.dts', '.dtsi', '.java', '.mk', '.lds')
dirs, files = [], []
for dp, dn, fn in os.walk('.'):
    dn[:] = [d for d in dn if d != '.git']
    for name in list(dn) + fn:
        p = os.path.join(dp, name)
        if not os.path.islink(p):
            continue
        tgt = os.path.realpath(p)
        if tgt.startswith(root + os.sep) and os.path.exists(tgt):
            continue                      # 仓库内有效软链，保留
        os.unlink(p)
        if name.endswith(SRCEXT) or ('.' in name and not name.startswith('.')):
            open(p, 'w').write('/* vendor/oplus 未公开源码，占位 */\n')
            files.append(p)
        else:
            os.makedirs(p, exist_ok=True)
            mk = os.path.join(p, 'Makefile')
            if not os.path.exists(mk) or os.path.getsize(mk) == 0:
                open(mk, 'w').write('obj-y += stub.o\n')
            if not os.path.exists(os.path.join(p, 'stub.c')):
                open(os.path.join(p, 'stub.c'), 'w').write(
                    '/* vendor/oplus 未公开源码，占位以产出 built-in.o */\n'
                    'int oplus_stub_placeholder;\n')
            if not os.path.exists(os.path.join(p, 'Kconfig')):
                open(os.path.join(p, 'Kconfig'), 'w').write('# placeholder\n')
            dirs.append(p)
print('  目录桩 %d 个, 文件桩 %d 个' % (len(dirs), len(files)))
PY

echo "===== 2. 迭代补齐 Kconfig 引用（Kconfig 把 #ifdef 当注释，source 恒定生效）====="
for i in $(seq 1 60); do
  out=$(make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig 2>&1) && { echo "  olddefconfig 通过（第 $i 轮）"; break; }
  miss=$(echo "$out" | grep -o 'can.t open file "[^"]*"' | head -1 | sed 's/.*"\(.*\)"/\1/')
  if [ -z "$miss" ]; then
    echo "  无法识别的配置错误:"; echo "$out" | tail -15; exit 1
  fi
  mkdir -p "$(dirname "$miss")"; printf '# placeholder\n' > "$miss"
done

echo "===== 3. 全局把 -Werror 降级（MTK 老树 + 新 GCC 警告太多）====="
grep -rl -- '-Werror' --include=Makefile --include='*.mk' . 2>/dev/null | while read -r f; do
  sed -i 's/-Werror\([^a-z-]\)/-Wno-error\1/g; s/-Werror$/-Wno-error/' "$f"
done
echo "  剩余硬 -Werror: $(grep -rn -- '-Werror[^a-z-]' --include=Makefile . 2>/dev/null | wc -l)"

echo "===== 3b. 去掉 ksm_flock / blk_crypto_flock 的裸 inline（GCC 不为它生成外部定义）====="
sed -i 's/^inline void ksm_flock/void ksm_flock/' block/keyslot-manager.c include/linux/keyslot-manager.h
sed -i 's/^inline void blk_crypto_flock/void blk_crypto_flock/' block/blk-crypto.c include/linux/blk-crypto.h
grep -h "void ksm_flock\|void blk_crypto_flock" block/keyslot-manager.c include/linux/keyslot-manager.h include/linux/blk-crypto.h | head -4

echo "===== 3c. 裸 #if OPLUS_FEATURE_X 改成 #if defined(...) ====="
python3 - <<'PY'
import os, re
pat = re.compile(r'^#if([ \t]+)((?:OPLUS|OPPO)_FEATURE_[A-Za-z0-9_]+)\s*$', re.M)
n = 0
for dp, dn, fn in os.walk('.'):
    dn[:] = [d for d in dn if d != '.git']
    for f in fn:
        if not f.endswith(('.c', '.h')):
            continue
        p = os.path.join(dp, f)
        try:
            s = open(p, encoding='utf8', errors='ignore').read()
        except Exception:
            continue
        if '#if' not in s or '_FEATURE_' not in s:
            continue
        s2 = pat.sub(lambda m: '#if% sdefined(%s)' % (m.group(1), m.group(2)), s)
        if s2 != s:
            open(p, 'w', encoding='utf8').write(s2)
            n += 1
print('  改了 %d 个文件' % n)
PY

echo "===== 3d. cam_cal.h 自带上结构体定义 ====="
python3 - <<'PY'
p = 'drivers/misc/mediatek/cam_cal/inc/cam_cal.h'
s = open(p).read()
if 'cam_cal_define.h' not in s:
    s = s.replace('#include <linux/ioctl.h>', '#include <linux/ioctl.h>\n#include "cam_cal_define.h"', 1)
    open(p, 'w').write(s)
    print('  已加 include')
else:
    print('  已有，跳过')
PY

echo "===== 3e. soc/oplus/system/oppo_project.h 转发 ====="
mkdir -p include/soc/oplus/system
if [ ! -f include/soc/oplus/system/oppo_project.h ]; then
cat > include/soc/oplus/system/oppo_project.h <<'EOF'
/* 原路径缺失，转发到树内已有定义 */
#include <soc/oppo/oppo_project.h>
EOF
echo "  已建转发头"
fi

echo "===== 4. mm/slub.c 补 setup_page_debug 桩（关掉 MEMLEAK 宏后该桩消失）====="
python3 - <<'PY'
p = 'mm/slub.c'
s = open(p).read()
if s.count('setup_page_debug') >= 4:
    print('  已存在，跳过')
else:
    old = """#else
static inline void setup_object_debug(struct kmem_cache *s,
\t\t\tstruct page *page, void *object) {}

static inline int alloc_debug_processing"""
    new = """#else
static inline void setup_object_debug(struct kmem_cache *s,
\t\t\tstruct page *page, void *object) {}

static inline void setup_page_debug(struct kmem_cache *s,
\t\t\tvoid *addr, int order) {}

static inline int alloc_debug_processing"""
    if old not in s:
        raise SystemExit('!! slub.c 锚点未命中')
    open(p, 'w').write(s.replace(old, new, 1))
    print('  已插入')
PY

echo "===== 5. 唤醒统计头文件转发（原实现在 vendor/oplus）====="
python3 - <<'PY'
import os
d = 'drivers/soc/oppo/oppo_wakelock_profiler'
os.makedirs(d, exist_ok=True)
if not os.path.exists(os.path.join(d, 'Makefile')) or os.path.getsize(os.path.join(d, 'Makefile')) == 0:
    open(os.path.join(d, 'Makefile'), 'w').write('obj-y += stub.o\n')
if not os.path.exists(os.path.join(d, 'stub.c')):
    open(os.path.join(d, 'stub.c'), 'w').write('int oplus_stub_placeholder;\n')
open(os.path.join(d, 'oppo_wakelock_profiler_mtk.h'), 'w').write(
"""#ifndef __OPPO_WAKELOCK_PROFILER_MTK_H__
#define __OPPO_WAKELOCK_PROFILER_MTK_H__
/* 原实现在 vendor/oplus（不在本仓库），转发到树内已有声明头 */
#include <soc/oppo/oppo_wakelock_profiler.h>
#endif
""")
print('  ok')
PY

echo "===== 6. 保留 OPLUS_FEATURE_* 宏，剔除引用了缺失 vendor 头的几个 ====="
python3 - <<'PY'
import re
BLACK = {
    'OPLUS_FEATURE_UIFIRST',      # kernel/sched、mutex.h 里 include <linux/uifirst/...>
    'OPLUS_FEATURE_SPECIALOPT',   # kernel/sched/fair.c
    'OPLUS_FEATURE_HEALTHINFO',   # ion/proc 里 include <linux/oppo_healthinfo/...>
    'OPLUS_FEATURE_IOMONITOR',
    'OPLUS_FEATURE_FG_IO_OPT',
    'OPLUS_FEATURE_MM_FEEDBACK',
    # ---- 实现体在 vendor/oplus，公开树里只有调用点 ----
    'OPLUS_FEATURE_PHOENIX',              # 缺 oppo_phoenix/oppo_phoenix.h
    'OPLUS_FEATURE_CHG_BASIC',            # 缺 oplus_gauge/oplus_charger/oplus_vooc 全套
    'OPLUS_FEATURE_SENSOR',               # 缺 oppo_sensor_devinfo/sensor_devinfo.h
    'OPLUS_FEATURE_POWERINFO_STANDBY',    # 用 WS_CNT_OTHER，spm 里没定义
    'OPLUS_FEATURE_VIRTUAL_RESERVE_MEMORY',
    'OPLUS_FEATURE_MULTI_FREEAREA',
    'OPLUS_FEATURE_PROCESS_RECLAIM',
}
p = 'OplusKernelEnvConfig.mk'
txt = open(p).read().split('\n')
start = next(i for i, l in enumerate(txt) if l.lstrip().startswith('ALLOWED_MCROS'))
end = start
while txt[end].rstrip().endswith('\\'):
    end += 1
items = []
for l in txt[start:end + 1]:
    for tok in l.replace('ALLOWED_MCROS', ' ').replace(':=', ' ').replace('\\', ' ').split():
        if re.fullmatch(r'[A-Z0-9_]+', tok):
            items.append(tok)
kept = [x for x in items if x not in BLACK]
removed = [x for x in items if x in BLACK]
new = ['ALLOWED_MCROS := \\']
for i, x in enumerate(kept):
    new.append('\t%s%s' % (x, ' \\' if i < len(kept) - 1 else ''))
txt[start:end + 1] = new
open(p, 'w').write('\n'.join(txt))
print('  宏 %d 条；剔除: %s' % (len(kept), ','.join(removed) or '无'))
PY

echo "===== 6b. 缺失的 soc/oplus/*.h 自动转发到同名文件 ====="
python3 - <<'PY'
import os, re
idx = {}
for base in ('include', 'drivers'):
    for dp, dn, fn in os.walk(base):
        for f in fn:
            if f.endswith('.h'):
                idx.setdefault(f, os.path.join(dp, f))
need = set()
for dp, dn, fn in os.walk('.'):
    dn[:] = [d for d in dn if d != '.git']
    for f in fn:
        if not f.endswith(('.c', '.h', '.S')):
            continue
        try:
            s = open(os.path.join(dp, f), encoding='utf8', errors='ignore').read()
        except Exception:
            continue
        for m in re.finditer(r'#\s*include\s+[<"](soc/oplus/[^">]+)[">]', s):
            need.add(m.group(1))
made = 0
for h in sorted(need):
    dst = os.path.join('include', h)
    if os.path.exists(dst):
        continue
    src = idx.get(os.path.basename(h))
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    guard = '__OPLUS_COMPAT_' + re.sub(r'\W', '_', h).upper() + '__'
    if src:
        rel = src[len('include/'):] if src.startswith('include' + os.sep) else src
        open(dst, 'w').write('#ifndef %s\n#define %s\n#include <%s>\n#endif\n'
                             % (guard, guard, rel.replace(os.sep, '/')))
    else:
        open(dst, 'w').write('/* vendor/oplus 未公开，占位 */\n')
    made += 1
print('  生成 %d 个转发/占位头' % made)
PY

echo "===== 6c. drivers/power/oplus 下两个充电头占位 ====="
mkdir -p drivers/power/oplus
for h in oplus_charger.h oplus_gauge.h; do
  if [ ! -f "drivers/power/oplus/$h" ]; then
    printf '/* vendor/oplus 未公开，占位 */\n' > "drivers/power/oplus/$h"
    echo "  占位 $h"
  fi
done

echo "===== 7. 摘掉 SECURE_GUARD（它引用了不存在的 rootguard 头文件）====="
sed -i '/^OPLUS_FEATURE_SECURE_GUARD=yes$/d' oplus_native_features.mk
echo "  剩余 $(grep -c 'OPLUS_FEATURE_SECURE_GUARD=yes' oplus_native_features.mk) 行"

echo "===== 8. 修 mm/vmscan.c 未使用变量 ====="
sed -i 's/^\tunsigned long totalswap = total_swap_pages;/\tunsigned long totalswap __maybe_unused = total_swap_pages;/' mm/vmscan.c
grep -q 'totalswap __maybe_unused' mm/vmscan.c && echo "  ok"

echo "===== 9. 改 defconfig：关私有特性 + 加入 A3 屏 ====="
python3 - <<'PY'
import re
p = 'arch/arm64/configs/oppo6771_defconfig'
s = open(p).read()
s = re.sub(r'^(CONFIG_(?:OPPO|OPLUS)[A-Z0-9_]*)="?[^"\n]*"?$', r'# \1 is not set', s, flags=re.M)
# 实现在 vendor 侧、用到了未定义全局变量的功能，必须关
for c in ('CONFIG_HSKEY_BLOCK',
          'CONFIG_VIRTUAL_RESERVE_MEMORY',
          'CONFIG_PHYSICAL_ANTI_FRAGMENTATION',
          'CONFIG_PROCESS_RECLAIM_ENHANCE',
          'CONFIG_LVTS_DYNAMIC_ENABLE_REBOOT'):
    s = re.sub(r'^%s=.*$' % c, '# %s is not set' % c, s, flags=re.M)
m = re.search(r'(?m)^CONFIG_CUSTOM_KERNEL_LCM="([^"]*)"', s)   # 必须锚行首，否则会命中被注释的旧行
vals = m.group(1).split()
if 'oppo17331_tianma_nt36672_1080p_dsi_vdo' not in vals:
    vals.append('oppo17331_tianma_nt36672_1080p_dsi_vdo')
    s = s[:m.start()] + 'CONFIG_CUSTOM_KERNEL_LCM="%s"' % ' '.join(vals) + s[m.end():]
# A3 实验分支：用 500 代驱动（500 内核能过 LK，TEE 死等由 nq.c 补丁兜底）
s = re.sub(r'(?m)^CONFIG_TRUSTONIC_TEE_VERSION=.*$', 'CONFIG_TRUSTONIC_TEE_VERSION=500', s)
open(p, 'w').write(s)
print('  屏列表共 %d 个' % len(vals))
print('  TEE 驱动代次 -> 500 (a3 tee-debug 分支)')
PY

echo "===== 9b. 硬编码 TEE 驱动目录为 500（a3 tee-debug 分支）====="
python3 - <<'PY'
mk = ('ifeq ($(CONFIG_TRUSTONIC_TEE_SUPPORT),y)\n'
      '\tobj-$(CONFIG_TRUSTONIC_TEE_SUPPORT) += 500/\n'
      'endif\n')
open('drivers/misc/mediatek/gud/Makefile', 'w').write(mk)
inc = ('ifeq ($(CONFIG_TRUSTONIC_TEE_SUPPORT),y)\n'
       '    ccflags-y += -I$(srctree)/drivers/misc/mediatek/gud/500/MobiCoreDriver/public\n'
       '    ccflags-y += -I$(srctree)/drivers/misc/mediatek/gud/500/MobiCoreDriver/public/GP\n'
       'endif\n')
open('drivers/misc/mediatek/gud/Makefile.include', 'w').write(inc)
print('  gud/Makefile -> 500')
print('  gud/Makefile.include -> 500')
PY
grep -n '500/' drivers/misc/mediatek/gud/Makefile || { echo "!! Makefile 未改写"; exit 1; }

echo "===== 10. 生成 A3 屏驱动 ====="
python3 - <<'PY'
import re, os
src_dir = 'drivers/misc/mediatek/lcm/nt36672_fhdp_dsi_vdo_auo_laneswap'
src = os.path.join(src_dir, 'nt36672_fhdp_dsi_vdo_auo_laneswap.c')
dst_dir = 'drivers/misc/mediatek/lcm/oppo17331_tianma_nt36672_1080p_dsi_vdo'
dst = os.path.join(dst_dir, 'oppo17331_tianma_nt36672_1080p_dsi_vdo.c')
os.makedirs(dst_dir, exist_ok=True)
s = open(src).read()

s = s.replace('#define FRAME_HEIGHT\t\t(2160)', '#define FRAME_HEIGHT\t\t(2280)')
s = s.replace('#define LCM_PHYSICAL_HEIGHT\t(136080)', '#define LCM_PHYSICAL_HEIGHT\t(143640)')
s = s.replace('params->dsi.vertical_frontporch = 20;', 'params->dsi.vertical_frontporch = 25;')
s = s.replace('params->dsi.horizontal_backporch = 20;', 'params->dsi.horizontal_backporch = 30;')
s = s.replace('params->dsi.lane_swap_en = 1;', 'params->dsi.lane_swap_en = 0;')

tbl = """static struct LCM_setting_table init_setting_vdo[] = {
\t{0xFF, 1, {0x23}},
\t{0xFB, 1, {0x01}},
\t{0x11, 1, {0x01}},
\t{0x12, 1, {0x7E}},
\t{0x15, 1, {0x6E}},
\t{0x16, 1, {0x0B}},
\t{0x45, 1, {0xF6}},
\t{0x46, 1, {0xF3}},
\t{0x47, 1, {0xF0}},
\t{0x48, 1, {0xED}},
\t{0x49, 1, {0xEA}},
\t{0x4A, 1, {0xE7}},
\t{0x4B, 1, {0xE4}},
\t{0x4C, 1, {0xE1}},
\t{0x4D, 1, {0xDE}},
\t{0x4E, 1, {0xDB}},
\t{0x4F, 1, {0xD8}},
\t{0x50, 1, {0xD5}},
\t{0x51, 1, {0xD2}},
\t{0x52, 1, {0xCF}},
\t{0x53, 1, {0xCC}},
\t{0x54, 1, {0xC9}},
\t{0x6F, 1, {0x00}},
\t{0x70, 1, {0x44}},
\t{0x71, 1, {0x9A}},
\t{0x05, 1, {0x24}},
\t{0x07, 1, {0x20}},
\t{0x08, 1, {0x04}},
\t{0x09, 1, {0x00}},
\t{0xFF, 1, {0x25}},
\t{0xFB, 1, {0x01}},
\t{0x05, 1, {0x04}},
\t{0xFF, 1, {0x20}},
\t{0xFB, 1, {0x01}},
\t{0x62, 1, {0xBA}},
\t{0xFF, 1, {0x10}},
\t{0xFB, 1, {0x01}},
\t{0x11, 0, {} },
\t{REGFLAG_DELAY, 130, {} },
\t{0x51, 1, {0xFF} },
\t{0x53, 1, {0x2C} },
\t{0x55, 1, {0x02} },
\t{0x35, 1, {0x00} },
\t{0x29, 0, {} },
\t{REGFLAG_DELAY, 20, {} },
\t{REGFLAG_END_OF_TABLE, 0x00, {} }
};"""
s = re.sub(r'static struct LCM_setting_table init_setting_vdo\[\] = \{.*?\n\};', tbl, s, count=1, flags=re.S)

s = s.replace('nt36672_fhdp_dsi_vdo_auo_laneswap_lcm_drv', 'oppo17331_tianma_nt36672_1080p_dsi_vdo_lcm_drv')
s = s.replace('.name = "oppo17331_tianma_nt36672_1080p_dsi_vdo_lcm_drv"',
              '.name = "oppo17331_tianma_nt36672_1080p_dsi_vdo"')
open(dst, 'w').write(s)

mk = open(os.path.join(src_dir, 'Makefile')).read()
mk = mk.replace('nt36672_fhdp_dsi_vdo_auo_laneswap.o', 'oppo17331_tianma_nt36672_1080p_dsi_vdo.o')
open(os.path.join(dst_dir, 'Makefile'), 'w').write(mk)
print('  已生成', dst)
PY

echo "===== 11. 把驱动注册进 lcm 列表 ====="
python3 - <<'PY'
drv = 'oppo17331_tianma_nt36672_1080p_dsi_vdo'

p = 'drivers/misc/mediatek/lcm/mt65xx_lcm_list.h'
s = open(p).read()
if drv not in s:
    s = s.replace('#include <lcm_drv.h>',
                  '#include <lcm_drv.h>\nextern struct LCM_DRIVER %s_lcm_drv;' % drv, 1)
    open(p, 'w').write(s)

p = 'drivers/misc/mediatek/lcm/mt65xx_lcm_list.c'
s = open(p).read()
if '%s_lcm_drv,' % drv not in s:
    i = s.index('struct LCM_DRIVER *lcm_driver_list[] = {')
    j = s.index('\n};', i)
    s = s[:j] + '\n\t&%s_lcm_drv,' % drv + s[j:]
    k = s.index('unsigned char lcm_name_list[][128] = {')
    m = s.index('\n};', k)
    s = s[:m] + '\n\t"%s",' % drv + s[m:]
    open(p, 'w').write(s)
    print('  list ok')
PY

echo "===== 完成 ====="

echo "===== 11. 电源子系统：drivers/power/oplus 头文件补齐 ====="
python3 - "$K" <<'PYEOF'
import os, sys
os.chdir(sys.argv[1])
d = 'drivers/power/oplus'
os.makedirs(os.path.join(d, 'charger_ic'), exist_ok=True)
os.makedirs(os.path.join(d, 'gauge_ic'), exist_ok=True)

gauge = '''#ifndef __A3_STUB_OPLUS_GAUGE_H__
#define __A3_STUB_OPLUS_GAUGE_H__
/* vendor/oplus 未公开；按 mtk_battery.c 实际引用补出结构体骨架 */
struct oplus_gauge_operations {
\tint (*get_battery_mvolts)(void);
\tint (*get_battery_temperature)(void);
\tint (*get_batt_remaining_capacity)(void);
\tint (*get_battery_soc)(void);
\tint (*get_average_current)(void);
\tint (*get_prev_batt_fcc)(void);
\tint (*get_battery_fcc)(void);
\tint (*get_battery_cc)(void);
\tint (*get_battery_soh)(void);
\tint (*get_battery_authenticate)(void);
\tint (*set_battery_full)(void);
\tint (*get_prev_battery_mvolts)(void);
\tint (*get_prev_battery_temperature)(void);
\tint (*get_prev_battery_soc)(void);
\tint (*get_prev_average_current)(void);
\tint (*get_prev_batt_remaining_capacity)(void);
\tint (*get_battery_mvolts_2cell_max)(void);
\tint (*get_battery_mvolts_2cell_min)(void);
\tint (*get_prev_battery_mvolts_2cell_max)(void);
\tint (*get_prev_battery_mvolts_2cell_min)(void);
\tint (*update_battery_dod0)(void);
\tint (*update_soc_smooth_parameter)(void);
};

struct oplus_gauge_chip {
\tstruct oplus_gauge_operations *gauge_ops;
\tvoid *client;
\tvoid *dev;
};

int oplus_gauge_init(struct oplus_gauge_chip *chip);
#endif
'''
open(os.path.join(d, 'oplus_gauge.h'), 'w').write(gauge)

others = ['oplus_charger.h', 'oplus_vooc.h', 'oplus_adapter.h',
          'oplus_short.h', 'charger_ic/op_charge.h', 'gauge_ic/oplus_bq27541.h']
for h in others:
    p = os.path.join(d, h)
    guard = '__A3_STUB_' + h.replace('/', '_').replace('.', '_').upper() + '__'
    open(p, 'w').write('#ifndef %s\n#define %s\n/* vendor/oplus 未公开；引用符号由 auto_stub 兜底 */\n#endif\n' % (guard, guard))
print('  drivers/power/oplus 头文件 %d 个' % (len(others) + 1))
PYEOF

echo "===== 12. f_accessory.c：VENDOR_EDIT 分支用了未声明的 flags ====="
python3 - <<'PYEOF'
p = 'drivers/usb/gadget/function/f_accessory.c'
s = open(p).read()
anchor = '''\tif (length >= ACC_STRING_SIZE)
\t\tlength = ACC_STRING_SIZE - 1;

\tspin_lock_irqsave(&dev->lock, flags);'''
if 'unsigned long flags;\n\tspin_lock_irqsave(&dev->lock, flags);' in s:
    print('  已修，跳过')
elif anchor in s:
    s = s.replace(anchor, '''\tif (length >= ACC_STRING_SIZE)
\t\tlength = ACC_STRING_SIZE - 1;

\t{
\tunsigned long flags;
\tspin_lock_irqsave(&dev->lock, flags);''', 1)
    s = s.replace('''\tspin_unlock_irqrestore(&dev->lock, flags);

#else
\tif (string_dest) {''', '''\tspin_unlock_irqrestore(&dev->lock, flags);
\t}

#else
\tif (string_dest) {''', 1)
    open(p, 'w').write(s)
    print('  已加 flags 声明')
else:
    print('  !! 锚点未命中，跳过')
PYEOF

echo "===== 13. a3_stub：缺失符号弱定义（放进 drivers/misc 本体，保证一定被链）====="
python3 - "$K" <<'PYEOF'
import os, sys
os.chdir(sys.argv[1])

SYMS = """is_project get_PCB_Version get_project get_Operator_Version get_eng_version
hans_report mt6360_get_vbus_status get_charger_by_name charger_dev_enable_otg
charger_dev_set_boost_current_limit charger_dev_kick_wdt charger_dev_notify
charger_device_register charger_device_unregister oplus_get_prop_status
oplus_gauge_get_batt_temperature oplus_gauge_get_batt_current oplus_gauge_init
oplus_is_vooc_project oplus_chg_set_otg_online""".split()

body = ['/* 自动生成：被 defconfig 裁掉的 vendor 符号，弱定义兜底 */']
for s in SYMS:
    body.append('__attribute__((weak)) long %s(void) { return 0; }' % s)
src = 'drivers/misc/a3_stub.c'
if not os.path.exists(src):
    open(src, 'w').write('\n'.join(body) + '\n')
    print('  a3_stub.c 生成，%d 个符号' % len(SYMS))

mk = 'drivers/misc/Makefile'
lines = open(mk).read().split('\n')
if not any('a3_stub' in l for l in lines):
    # 插到第一行之后，避免落在行尾续行的 obj 列表里被吞掉
    lines.insert(1, 'obj-y += a3_stub.o')
    open(mk, 'w').write('\n'.join(lines))
    print('  drivers/misc/Makefile 第 2 行插入 obj-y += a3_stub.o')
else:
    print('  Makefile 已含 a3_stub')

# 老的 auto_stub 目录保留但不参与编译，避免同名符号重复
old = 'drivers/misc/auto_stub'
if os.path.isdir(old):
    open(os.path.join(old, 'Makefile'), 'w').write('# disabled: 改用 drivers/misc/a3_stub.c\n')
print('  a3_stub 就绪')
PYEOF

echo "===== 14. 充电驱动：整目录排除（先点亮，充电后补）====="
python3 - <<'PYEOF'
import re
p = 'arch/arm64/configs/oppo6771_defconfig'
s = open(p).read()
add = ['CONFIG_MTK_CHARGER', 'CONFIG_MTK_SMART_CHARGER', 'CONFIG_MTK_PUMP_EXPRESS_PLUS_SUPPORT']
for c in add:
    s = re.sub(r'^%s=.*$' % c, '# %s is not set' % c, s, flags=re.M)
    if ('# %s is not set' % c) not in s:
        s += '\n# %s is not set\n' % c
open(p, 'w').write(s)
print('  已关: ' + ', '.join(add))
PYEOF

echo "===== 15. 占位 stub.c 改成 static，修 vmlinux 链接期 multiple definition ====="
python3 - <<'PYEOF'
# 每个占位目录都写了一个全局 int oplus_stub_placeholder;，链接 vmlinux 时全部撞车：
#   aarch64-linux-gnu-ld: multiple definition of `oplus_stub_placeholder'
# 改成 static（外加 unused 压警告），各目录产物就互不干扰了。
import os
n = 0
for dp, dn, fn in os.walk('.'):
    dn[:] = [d for d in dn if d != '.git']
    if 'stub.c' not in fn:
        continue
    p = os.path.join(dp, 'stub.c')
    s = open(p).read()
    if 'oplus_stub_placeholder' not in s:
        continue
    s = s.replace('int oplus_stub_placeholder;',
                  'static int __attribute__((unused)) oplus_stub_placeholder;')
    open(p, 'w').write(s)
    n += 1
print('  改写 %d 个 stub.c' % n)
PYEOF

echo "===== 16. entry.S：去掉 adr oplus_root_check（短跳转够不到 .text 里的桩）====="
python3 - <<'PYEOF'
# arch/arm64/kernel/entry.S 里 CONFIG_OPLUS_ROOT_CHECK 分支用
#   adr x16, oplus_root_check        # ±1MB 短跳转
# 把系统调用入口换成 OPPO 的 root 检查。实现不在公开树，桩放在 .text 里超出范围：
#   relocation truncated to fit: R_AARCH64_ADR_PREL_LO21 against `oplus_root_check'
# 直接把它换回正常查系统调用表那一行，root 检查本就是 OPPO 私有功能，不需要。
p = 'arch/arm64/kernel/entry.S'
s = open(p).read()
old = '\tadr x16, oplus_root_check'
new = '\tldr\tx16, [stbl, xscno, lsl #3]\t// a3: 去掉 oplus_root_check 短跳转'
n = s.count(old)
if n:
    open(p, 'w').write(s.replace(old, new))
print('  entry.S 替换 %d 处' % n)
PYEOF

echo "===== 17. A3 调试：500 驱动 nq.c 加探针 + TEE 超时兜底 ====="
python3 - <<'PYEOF'
p = 'drivers/misc/mediatek/gud/500/MobiCoreDriver/nq.c'
s = open(p, encoding='utf8', errors='ignore').read()
if 'a3_tee_wait' in s:
    print('  已改，跳过')
    raise SystemExit(0)

# 1) fc_nsiq 前后加探针
old1 = '''	/* First empty N-SIQ to setup of the MCI structure */
	ret = fc_nsiq(0, 0);'''
new1 = '''	/* First empty N-SIQ to setup of the MCI structure */
	mc_dev_info("a3: before fc_nsiq\\n");
	ret = fc_nsiq(0, 0);
	mc_dev_info("a3: after fc_nsiq ret=%d\\n", ret);'''
if old1 not in s:
    raise SystemExit('!! nq.c 锚点1(fc_nsiq) 未命中')
s = s.replace(old1, new1, 1)

# 2) do-while 加计数 + 前 5 次打印状态
old2 = '''	do {
		u32 status = 0;
		u32 timeslice;

		ret = fc_info(MC_EXT_INFO_ID_MCI_VERSION, &status, NULL);'''
new2 = '''	{
	unsigned int a3_tee_wait = 0;
	do {
		u32 status = 0;
		u32 timeslice;

		ret = fc_info(MC_EXT_INFO_ID_MCI_VERSION, &status, NULL);
		if (a3_tee_wait < 5)
			mc_dev_info("a3: fc_info loop %u status=0x%x ret=%d\\n",
				    a3_tee_wait, status, ret);'''
if old2 not in s:
    raise SystemExit('!! nq.c 锚点2(do-while) 未命中')
s = s.replace(old2, new2, 1)

# 3) NOT_INITIALIZED 分支里加超时跳出
old3 = '''			/* No need to loop like mad */
			if (ret == -EAGAIN)
				usleep_range(100, 500);

			break;'''
new3 = '''			/* No need to loop like mad */
			if (ret == -EAGAIN)
				usleep_range(100, 500);
			if (++a3_tee_wait > 500) {
				mc_dev_info("a3: TEE init timeout(500), continue anyway\\n");
				ret = 0;
				goto out;
			}

			break;'''
if old3 not in s:
    raise SystemExit('!! nq.c 锚点3(超时) 未命中')
s = s.replace(old3, new3, 1)

# 4) 补上外层大括号
old4 = '''	} while (ret == -EAGAIN);

out:'''
new4 = '''	} while (ret == -EAGAIN);
	}

out:'''
if old4 not in s:
    raise SystemExit('!! nq.c 锚点4(闭合) 未命中')
s = s.replace(old4, new4, 1)

open(p, 'w', encoding='utf8').write(s)
print('  nq.c 已改造：探针 x2 + status 采样 + 500 次超时兜底')
PYEOF

echo "===== 完成 ====="