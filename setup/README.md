# 通过 ADB 准备手机环境

适用 ARM64 Android、KernelSU 和 Termux。电脑需要 Bash、adb、curl、tar、base64、sha256sum。手机解锁并允许 USB 调试，首次安装和装包需要联网。多台设备用 `--serial <id>` 指定。

先运行 `./setup/setup.sh check` 确认设备。新机用 `./setup/setup.sh all`，已有环境先运行 `./setup/setup.sh verify`，只修失败的阶段。

| 阶段（按 all 执行顺序） | 用途 |
|---|---|
| `check` | 读取设备、root 和 Termux 初始化状态。 |
| `termux` | 安装缺失的 Termux，授予存储和通知权限，初始化共享目录。重装 APK 用 `--reinstall-termux`。 |
| `packages` | 安装基础包，清单见 `phone/packages.sh`。可选包不参与验收。 |
| `claude` | 安装 glibc-runner 和 Claude Code，校验后更新，合并用户配置。手机上也可用 `claude-update`。 |
| `skill` | 替换手机端 skill，保留旧版目录。个人文件请放在同步目录外。 |
| `module` | 使用手机上已有的模块源码。首次安装或底层组件更新后需重启。 |
| `verify` | 检查基础包、版本、权限、共享目录、skill 文件和模块状态。 |

退出码：`0` 检查通过，`1` 失败，`2` 模块未生效。首次安装后重启再验；若仍为 `2`，不要当作安装成功。版本检查不测试账号登录。

## 常见问题

- 自动下载使用 GitHub 发布清单核对 SHA-256。`--apk <file>` 使用自行验证的本地文件。GitHub 和 F-Droid 签名不同，不能直接覆盖；卸载会丢失数据。
- 存储不可读：确认 Termux 有「所有文件访问权限」，在应用中运行 `termux-setup-storage`。ADB 下以应用身份检查时还要保留 Android 附加组，特别是 `9997`。
- 软件包联网失败：打开 Termux 等待初始化完成，再重试相应阶段。
- 没有电脑时，可在 Termux 中从仓库根目录分别运行 `bash setup/phone/packages.sh` 和 `bash setup/phone/claude.sh`。登录信息、凭据和个人记忆需单独恢复。

## 同步前后

`skill` 和包含它的 `all` 用电脑上的版本替换活动目录，不合并手机端改动。升级时旧目录会移至 **Termux 家目录**下的 `.phone-ops-backup.XXXXXX/phone-ops`（随机后缀，以输出为准）。首次安装没有旧版，不生成备份。镜像不打包；旧镜像留在备份里，不会自动出现在新目录中。

先确认旧目录没有正在被使用的文件，尤其是已挂载的镜像。同步后先体检、对比修改，再自行决定保留哪些备份。备份不会自动清理，也不是异机备份，卸载 Termux 仍可能丢失。出现 `.phone-ops.previous` 时先核对新旧目录，不要直接删除或反复执行同步。

## 维护者测试（不连手机）

改了 `usbctl`、`hidctl.py`、`latest-photo.sh` 或本目录 `setup.sh` 后，在电脑上跑离线回归测试，用临时目录和 `/dev/null` 验证，不需要 ADB 或真机：

```bash
bash setup/tests/regression.sh   # 配置写入/校验、USB 重置失败、存储状态核对、HID 键名、照片搜索
bash setup/tests/skill-sync.sh   # skill 同步：首次安装、旧目录备份、失败回滚
```

日常使用和安装流程不需要跑这些测试，它们只给维护脚本的人做改动验证用。
