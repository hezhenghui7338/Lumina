# Test Cases

## 审核摘要

自动用例检查续读候选、查阅状态、滚动偏移与现有进度规则。原生窗口用例检查真实点击、重启后续读、跨书返回和摘要等待时的原文阅读。

## Scope

已有 `ReaderSegmentListGeometryTests.swift` 检查段跳转和进度门闩，`ReaderOriginalSearchTests.swift` 检查命中定位，`LibraryViewModelMergeTests.swift` 检查本地进度合并。新增用例补齐续读目标与查阅出发位置，保留相关旧用例作回归。

## Environment

自动用例用 macOS XCTest、本地样本和独立偏好设置。窗口用例使用隔离的本地书库、三个有唯一段落标记的长文本，摘要等待路径可关闭自动摘要。测试不依赖真实模型响应。

## Cases

| ID | 场景 | 对应规格 | 前置事实、动作及预期 | 证明范围与失败示例 | 类型 |
| --- | --- | --- | --- | --- | --- |
| RC01 | 升级后续读和无效候选 | 默认书架一键续读 | 模拟首选、AI 导读、正文、垃圾桶、处理中和读完，检查候选和显示位置 | 过滤与排序，垃圾桶书籍出现即失败 | XCTest 单元 |
| RC02 | 后续定位保留首次出发位置 | 查证后一键回到出发处 | 从 A 出发，连续定位并清除，核对原书、模式、段内信息与清除结果 | 状态生命周期，第二次跳转覆盖出发处即失败 | XCTest 单元 |
| RC03 | 变化后的段和偏移 | 查证后一键回到出发处 | 原段换序、被替换或旧偏移超出段落，验证稳定标识和回退位置。在 AppKit 滚动区验证段内偏移 | 位置计算和实际滚动几何，跳到被换掉的段或超出段高度即失败 | XCTest 单元 |
| RC04 | 重启后从默认书架续读 | 默认书架一键续读 | A 读到第 4 段原文，退出应用、重开，从入口点一次 | 原生完整路径，检查书名、段标题和原文模式 | 窗口端到端 |
| RC05 | 同书查证及恢复模式 | 查证后一键回到出发处 | 在摘要或原文的可辨识文字处查找命中、目录或笔记，返回一次 | 原生窗口，核对原文字和模式，返回段首即失败 | 窗口端到端 |
| RC06 | 跨书查阅、返回和主动切书 | 默认书架一键续读、查证后一键回到出发处 | 在 A 中部查 B、再查 C，返回 A。返回书架核对 A 为续读目标，再正常打开 B 并回书架核对 B | 原生窗口，第二次跳转、点查书即改续读目标均会失败 | 窗口端到端 |
| RC07 | 摘要未完成时顺序浏览原文 | 顺序阅读可继续查看原文 | 打开未摘要的多段书，在段内选择原文，向下继续至相邻段 | 原生窗口，原文入口在等待态不可用或连续滚动失败即失败 | 窗口端到端 |
| RC08 | 查阅仍遵守进度门闩 | 查证后一键回到出发处 | 跳转后观察原进度，经过三个不同段或选择「留在此处」，检查保存结果 | 现有 XCTest 门闩规则，跳转落点被提前写入即失败 | XCTest 回归 |
| RC09 | 跨书查询不写入打开记录和落点进度 | 默认书架一键续读、查证后一键回到出发处 | 在真实阅读器模型中加载一本未读书的第 3 段，检查选中段、保存段与 HTTP 请求 | 模型到 HTTP 客户端。如果发送打开书籍请求、写入落点进度或未定位第 3 段即失败 | XCTest 集成 |

## Run Plan

```sh
xcodebuild test -project apps/macos/Lumina.xcodeproj -scheme Lumina -destination 'platform=macOS' -parallel-testing-enabled NO -only-testing:LuminaTests/ReadingContinuityTests -only-testing:LuminaTests/ReadingProgressTests -only-testing:LuminaTests/ReadingProgressStoreTests -only-testing:LuminaTests/ReaderOriginalSearchTests
```

窗口路径按 RC04–RC07 逐项检查，记录实际完成情况。
