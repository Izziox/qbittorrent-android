# 测试

## 自动化（`test.yml`）

1. **patch-check**：对 4.3.9 / 4.6.7 / 5.2.3 / 5.3.0 / 5.3.1 / 5.3.2 的官方源码试打移植补丁，
   断言关键标记（共享库化、JNI 桥接、翻译可选化、rcc `--no-zstd`、异常兜底），
   防止升级 qBittorrent 版本时补丁失效（5.2.4 补丁集与 5.2.3 相同，未单列）
2. **unit-tests**：JVM 单元测试（`./gradlew test`），覆盖 `QbtConfig` 的配置写入/改写/端口校验
3. **emulator-smoke**：构建工作流成功后自动触发，在 Android 30 模拟器（x86_64 + ARM 指令翻译）
   安装 APK，通过 `adb forward` 轮询 WebUI 并断言 `/api/v2/app/version`；失败时上传 logcat

触发条件：push / PR 到 main 时跑 1、2；构建工作流完成后跑 3。

> **模拟器限制**：x86_64 模拟器的 ARM 翻译层没有实现 `fcvtzs`（double→int）等基线指令，
> qBittorrent 一计算 BT 状态就可能 SIGILL。因此 BT 行为不在模拟器上验证，改由真机脚本覆盖。

**复用已有构建产物跑冒烟**（不触发编译）：

```bash
gh workflow run test.yml -f build_run_id=<构建 run id>
gh workflow run test.yml          # 留空则取最近一次成功构建
```

APK artifact 保留 90 天。只有 APK 内容真的改了（Java / qb 补丁 / Qt 补丁）才需要重新构建。

## 真机功能测试

`ci/smoke-functional.sh` 覆盖模拟器无法验证的 BT 行为。脚本支持指定设备、期望版本，
每次运行会停止三个 qBittorrent 包，只启动命令行指定的包，避免默认 WebUI 端口冲突，
并自动清理 forward/reverse、临时文件和测试种子：

```bash
  ANDROID_SERIAL=<serial> WEBSEED_PORT=18899 \
  bash ci/smoke-functional.sh <包名> <qBittorrent版本> 8080

例如：

  ANDROID_SERIAL=966f1039 bash ci/smoke-functional.sh \
    com.qbittorrent.android.qb439 4.3.9 8080
```

前置：设备已连接（`adb devices` 可见），应用已安装。脚本会负责启动目标包并等待 WebUI 就绪。

测试内容：

- 种子往返：添加 → 查询 → 停止 → 恢复 → 删除，并检查 `save_path`
- 离线 web seed 真实下载：本机起临时 HTTP 服务 + `adb reverse`，下载完成后比对设备端文件 SHA1
- 非法 URL / 畸形磁力 / 损坏 `.torrent`：断言进程不崩溃（不同 qb 版本返回码不同）
- VueTorrent 页面可达；测试结束清理种子、文件与 `adb reverse`

Windows 下运行需注意：

- 脚本会自动选择 `python3`、`python` 或 `py -3`
- 临时文件放在 `SMOKE_TMP_DIR` 或系统临时目录，HTTP 服务按 PID 清理
- 建议在 Git Bash 中运行，并用 `ANDROID_SERIAL` 指定设备
- 默认 WebSeed 端口按脚本进程动态选择，也可以用 `WEBSEED_PORT` 指定

Windows 原生 Python 不识别 Git Bash 的 `/tmp` 路径时，请把 `SMOKE_TMP_DIR` 设置为 Windows 绝对路径，例如 `C:/Users/<用户名>/AppData/Local/Temp/qbt-smoke`。
如果设置了 `MSYS_NO_PATHCONV=1`，Windows 原生 curl 的 `/dev/null` 输出路径可能导致就绪探测失败。应核对 curl 退出码与 HTTP 服务日志，必要时在本地脚本副本中使用 `NUL`，并等待 HTTP 服务真正就绪后执行探测。

## v1.3.0 发布前验证

2026-12-26 在小米 14 上，对 4.3.9 / 4.6.7 / 5.3.2 三个最终 APK 逐一执行功能回归，均通过上述种子往返、离线下载与 SHA1 校验、VueTorrent 中文资源及非法输入测试。测试期间未发现进程重启或崩溃日志。

本轮未重新覆盖 Android 9 实机、完整界面交互或 JVM 单元测试。此前本地 `QbtConfigTest` 存在初始化 `ClassNotFoundException`，本轮未处理该问题。功能回归结果不代表所有自动化测试均已通过。
