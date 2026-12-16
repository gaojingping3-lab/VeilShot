# VeilShot (RootHide · iOS 15–17)

零第三方 App 注入的 SpringBoard 系统级截屏防反推遮挡插件（RootHide `arm64e`）。

## v3.0.1 更新内容
- 修复锁屏状态下 `refreshVisibilityAndAppearance` 与 `exitDrawMode` 互调导致的栈溢出循环注销 bug。
- 内置防循环注销熔断器（45 秒内连续异常重启自动休眠保护）。
- 锁屏期零建窗，真正解锁后按需挂载到 iOS 17 主屏场景（`embeddedDisplayWindowScene`）。
- 零 `%hook` 纯通知启动，`Vision.framework` 改为点击「一键 OCR」时按需 `dlopen` 懒加载。
- 修复截屏接口内存泄漏，并支持横竖屏旋转坐标映射。
