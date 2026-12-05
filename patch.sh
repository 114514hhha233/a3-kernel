#!/bin/bash
# 把 OPPO 公开的 mt6771 内核树改成"能编、且认 A3 屏"的样子
# 用法: bash patch.sh <内核源码目录>
set -e
K="${1:?用法: bash patch.sh <内核目录>}"
cd "$K"

echo "===== 1. 补齐悬空软链（指向 vendor/oplus 私有代码的 48 个目录）====="
python3 - <<'PY'
import os
missing = set()
for root, dirs, files in os.walk('.'):
    if '/.git' in root:
        continue
    for n in dirs + files:
        p = os.path.join(root, n)
        if os.path.islink(p) and not os.path.exists(p):
            missing.add(os.path.normpath(os.path.join(root, os.readlink(p))))
for t in sorted(missing):
    os.makedirs(t, exist_ok=True)
    for f in ('Kconfig', 'Makefile'):
        fp = os.path.join(t, f)
        if not os.path.exists(fp):
            open(fp, 'w').close()
print('  补了 %d 个目录' % len(missing))
PY

echo "===== 2. 补齐缺失的 Kconfig ====="
for f in \
  "mm/malloc_track/Kconfig.compat" \
  "drivers/misc/mediatek/sensor/2.0/oppo_virtual_sensor/elevator_detecthub/Kconfig" \
  "drivers/misc/mediatek/sensors-1.0/oppo_virtual_sensor/camera_protecthub/Kconfig" \
  "drivers/misc/mediatek/sensors-1.0/oppo_virtual_sensor/free_fallhub/Kconfig" \
  "drivers/misc/mediatek/sensors-1.0/oppo_virtual_sensor/pickup_detecthub/Kconfig" \
  "drivers/misc/mediatek/sensors-1.0/oppo_virtual_sensor/fp_displayhub/Kconfig" \
  "drivers/misc/mediatek/sensors-1.0/oppo_virtual_sensor/lux_aodhub/Kconfig" \
  "drivers/misc/mediatek/sensors-1.0/oppo_virtual_sensor/pedo_minutehub/Kconfig" \
  "drivers/misc/mediatek/sensors-1.0/oppo_virtual_sensor/oppo_activity_recognitionhub/Kconfig" \
  "drivers/misc/mediatek/sensors-1.0/oppo_virtual_sensor/tp_gesturehub/Kconfig"
do
  mkdir -p "$(dirname "$f")"; touch "$f"
done
echo "  ok"

echo "===== 3. 清空 OPPO 宏总开关 ====="
python3 - <<'PY'
p = 'OplusKernelEnvConfig.mk'
lines = open(p).read().split('\n')
out, i, done = [], 0, False
while i < len(lines):
    L = lines[i]
    if not done and L.lstrip().startswith('ALLOWED_MCROS'):
        out.append('ALLOWED_MCROS :=')
        while L.rstrip().endswith('\\'):
            i += 1
            L = lines[i]
        done = True
        i += 1
        continue
    out.append(L)
    i += 1
open(p, 'w').write('\n'.join(out))
print('  ALLOWED_MCROS 已清空')
PY

echo "===== 4. 摘掉 SECURE_GUARD（它引用了不存在的 rootguard 头文件）====="
sed -i '/^OPLUS_FEATURE_SECURE_GUARD=yes$/d' oplus_native_features.mk
echo "  剩余 $(grep -c 'OPLUS_FEATURE_SECURE_GUARD=yes' oplus_native_features.mk) 行"

echo "===== 5. 修 mm/vmscan.c 未使用变量 ====="
sed -i 's/^\tunsigned long totalswap = total_swap_pages;/\tunsigned long totalswap __maybe_unused = total_swap_pages;/' mm/vmscan.c
grep -q 'totalswap __maybe_unused' mm/vmscan.c && echo "  ok"

echo "===== 6. 改 defconfig：关私有特性 + 加入 A3 屏 ====="
python3 - <<'PY'
import re
p = 'arch/arm64/configs/oppo6771_defconfig'
s = open(p).read()
# 关掉所有 OPPO/OPLUS 私有配置（它们的实现在未公开的 vendor/oplus 里）
s = re.sub(r'^(CONFIG_(?:OPPO|OPLUS)[A-Z0-9_]*)="?[^"\n]*"?$', r'# \1 is not set', s, flags=re.M)
s = re.sub(r'^CONFIG_(?:OPPO|OPLUS)[A-Z0-9_]*=y$', lambda m: '# %s is not set' % m.group(0).split('=')[0], s, flags=re.M)
# 屏列表加入 A3
m = re.search(r'CONFIG_CUSTOM_KERNEL_LCM="([^"]*)"', s)
vals = m.group(1).split()
if 'oppo17331_tianma_nt36672_1080p_dsi_vdo' not in vals:
    vals.append('oppo17331_tianma_nt36672_1080p_dsi_vdo')
    s = s[:m.start()] + 'CONFIG_CUSTOM_KERNEL_LCM="%s"' % ' '.join(vals) + s[m.end():]
open(p, 'w').write(s)
print('  屏列表共 %d 个' % len(vals))
PY

echo "===== 7. 生成 A3 屏驱动 ====="
python3 - <<'PY'
import re, os
src_dir = 'drivers/misc/mediatek/lcm/nt36672_fhdp_dsi_vdo_auo_laneswap'
src = os.path.join(src_dir, 'nt36672_fhdp_dsi_vdo_auo_laneswap.c')
dst_dir = 'drivers/misc/mediatek/lcm/oppo17331_tianma_nt36672_1080p_dsi_vdo'
dst = os.path.join(dst_dir, 'oppo17331_tianma_nt36672_1080p_dsi_vdo.c')
os.makedirs(dst_dir, exist_ok=True)
s = open(src).read()

# 分辨率 1080x2280（模板是 2160）
s = s.replace('#define FRAME_HEIGHT\t\t(2160)', '#define FRAME_HEIGHT\t\t(2280)')
s = s.replace('#define LCM_PHYSICAL_HEIGHT\t(136080)', '#define LCM_PHYSICAL_HEIGHT\t(143640)')
# 时序按 A3 规格
s = s.replace('params->dsi.vertical_frontporch = 20;', 'params->dsi.vertical_frontporch = 25;')
s = s.replace('params->dsi.horizontal_backporch = 20;', 'params->dsi.horizontal_backporch = 30;')
# 不需要 lane swap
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

echo "===== 8. 把驱动注册进 lcm 列表 ====="
python3 - <<'PY'
drv = 'oppo17331_tianma_nt36672_1080p_dsi_vdo'

# 8.1 头文件加 extern
p = 'drivers/misc/mediatek/lcm/mt65xx_lcm_list.h'
s = open(p).read()
if drv not in s:
    s = s.replace('#include <lcm_drv.h>',
                  '#include <lcm_drv.h>\nextern struct LCM_DRIVER %s_lcm_drv;' % drv, 1)
    open(p, 'w').write(s)
    print('  header ok')

# 8.2 驱动指针数组末尾加一项
p = 'drivers/misc/mediatek/lcm/mt65xx_lcm_list.c'
s = open(p).read()
if '%s_lcm_drv,' % drv not in s:
    i = s.index('struct LCM_DRIVER *lcm_driver_list[] = {')
    j = s.index('\n};', i)
    s = s[:j] + '\n\t&%s_lcm_drv,' % drv + s[j:]
    # 8.3 名字数组同步加一项（保持两个数组下标一致）
    k = s.index('unsigned char lcm_name_list[][128] = {')
    m = s.index('\n};', k)
    s = s[:m] + '\n\t"%s",' % drv + s[m:]
    open(p, 'w').write(s)
    print('  list ok')
PY

echo "===== 完成 ====="
