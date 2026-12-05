#!/usr/bin/env python3
"""编译失败后自愈：把链接期缺失的 vendor 符号补成弱定义，下一轮 relink 即可。
用法: python3 autofix.py <build.log> <内核目录>
返回码 0 = 有新增修复（应再编一轮），1 = 没东西可修
"""
import os
import re
import sys

log_path, kdir = sys.argv[1], sys.argv[2]
stub = os.path.join(kdir, 'drivers/misc/auto_stub/stub_syms.c')

text = open(log_path, encoding='utf8', errors='ignore').read()

# 链接期未定义符号
und = set(re.findall(r"undefined reference to [`'\"]([A-Za-z_][A-Za-z0-9_]*)", text))
# 汇编期/编译器报的未声明全局变量（数据符号）
und |= set(re.findall(r"error: '([A-Za-z_][A-Za-z0-9_]*)' undeclared", text))

PREFIX = ('oplus', 'oppo', 'OPLUS', 'OPPO', 'sensor_devinfo', 'tpd_',
          'aw_', 'nvt_', 'synaptics_', 'goodix_')

cand = sorted(s for s in und if s.startswith(PREFIX))
if not cand:
    print('autofix: 没有可兜底的 vendor 符号')
    sys.exit(1)

old = open(stub, encoding='utf8').read() if os.path.exists(stub) else ''
have = set(re.findall(r'^\S*\s*([A-Za-z_][A-Za-z0-9_]*)\(void\)', old, re.M))
new = [s for s in cand if s not in have and (' %s(void)' % s) not in old]
if not new:
    print('autofix: 符号已全部兜底，无新增')
    sys.exit(1)

with open(stub, 'a', encoding='utf8') as f:
    for s in new:
        f.write('__attribute__((weak)) long %s(void) { return 0; }\n' % s)
print('autofix: 追加 %d 个弱定义 -> %s' % (len(new), ', '.join(new[:12])))
sys.exit(0)
