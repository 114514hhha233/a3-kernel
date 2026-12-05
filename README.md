# A3 内核编译（GitHub Actions）

两个文件就够：

- `.github/workflows/build.yml` —— 编译流程
- `patch.sh` —— 把 OPPO 公开树改成能编、且认 A3 屏的样子

## 流程在做什么

1. 装 `aarch64-linux-gnu-gcc` + bc/flex/bison/dtc
2. `git clone --depth 1 -b oppo/mt6771_r_11` 拉 OPPO 官方 mt6771 源码（4.14.186）
3. 跑 `patch.sh`：
   - 补齐 48 个指向 `vendor/oplus` 的悬空软链目录
   - 补 10 个缺失的 Kconfig
   - 清空 `ALLOWED_MCROS`（OPPO 宏总开关）
   - 摘掉 `OPLUS_FEATURE_SECURE_GUARD`
   - 关掉 defconfig 里所有 `CONFIG_OPPO*` / `CONFIG_OPLUS*`
   - 生成 `oppo17331_tianma_nt36672_1080p_dsi_vdo` 屏驱动（表取自原厂内核二进制）
   - 注册进 `mt65xx_lcm_list.c/.h`
4. 编译 `Image.gz-dtb`，产物上传为 artifact

## 需要的东西

GitHub 仓库（public，走的免费额度，不要钱），里面只有上面两个文件。

## 编译耗时

4 核 runner，MTK 全量内核大约 60~90 分钟。

## 产物

- `Image.gz-dtb` —— 内核 + 内嵌 base dtb，用于重打包 boot.img
- `Image.gz` / `Image`
- `mt6771.dtb`

## 注意

第一版故意关掉了 OPPO 私有特性（`CONFIG_OPLUS_CHARGER`、`OPPO_NFC`、`OPPO_HANS`、`OPPO_DEVICE_IFNO` 等 21 项）。
它们的实现在 `vendor/oplus/kernel/` 下，没有公开，编不过。

后果：能开机，但 VOOC 充电、NFC、OPPO 的后台冻结这些没有。
等能点亮之后再逐个往回补。
