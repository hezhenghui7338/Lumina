# Verification

STATUS: PENDING

## 环境

macOS arm64。本地签名构建使用独立的应用标识和测试引擎端口。样本书库位于临时目录，使用三个带定位文字的多段文本。测试流程未运行全量测试。

## 自动验证

- `openspec validate reading-continuity --strict` 通过。
- `git diff --check` 通过。
- 定向 XCTest 共 55 条，全部通过。运行 `ReadingContinuityTests`、`ReadingProgressTests`、`ReadingProgressStoreTests` 和 `ReaderOriginalSearchTests`。用例覆盖候选筛选、首次出发位置、AppKit 段内偏移恢复和临时定位的进度写入边界。
- RC09 通过真实阅读器模型及 HTTP 客户端加载未读书的第 3 段。测试确认第 3 段选中、原保存段保持为第 1 段，且客户端没有发送打开书籍或写入阅读进度的请求。

## 原生窗口验收

独立测试引擎成功启动，测试宿主成功读到书库。桌面应用发现超时，随后测试窗口连接失效。RC04–RC07 的窗口验收仍待完成，包括重启后点击续读、同书和跨书查阅返回，以及从待摘要段打开原文并继续顺读。
