# MusTag 引导与 Pro 联调

## 商品和权益

Debug 和 Release 使用同一个 Bundle ID `app.mustag` 和非消耗型商品 `app.mustag.pro.lifetime`。价格、销售地区和商品本地化在 App Store Connect 维护。应用无需购买服务密钥。免费与付费功能见 [MusTag Pro](README.md#mustag-pro)。

[StoreKitClient](Sources/Services/StoreKitClient.swift) 通过 StoreKit 2 读取商品，用 `displayPrice` 显示当前商店的价格。启动及回到前台时读取当前权益，运行期间监听交易更新。只接受 StoreKit 验证通过、商品 ID 和类型匹配、无到期日且未撤销的永久交易。用户点击“恢复购买”时才调用 `AppStore.sync()`，随后重新核对权益。加载价格失败时仍可恢复购买。

[ProStore](Sources/Core/ProStore.swift) 统一管理权益。取消、等待批准和验证失败均不会解锁。收到有效批准后开放 Pro，退款撤销后重新限制相关操作。保留重命名偏好，未解锁期间使用原文件名。解锁后需再次确认原操作，避免自动写入或恢复文件。

[“购买前询问”被拒绝时，StoreKit 不通知应用](https://developer.apple.com/documentation/storekit/testing-ask-to-buy-in-the-sandbox-environment)。因此，购买返回 `.pending` 时只提示请求已发送，用户可主动重试。购买进行中仍阻止并发操作。若已收到交易但验证未通过，继续阻止重复购买，用户可通过“恢复购买”核对权益。

[ProView](Sources/Views/ProView.swift) 从设置页和五个受限操作进入，按入口显示对应标题。保留底部的购买、恢复购买、隐私政策和用户条款入口。协议与设置共用中英文链接。

## 首次启动引导

仅在资料库成功读取、没有旧索引、内容和维护警告，且本机未完成引导时显示。三页和中英文文案均在本地，详见 [OnboardingView](Sources/Views/OnboardingView.swift) 和 [OnboardingElements](Sources/Views/OnboardingElements.swift)。沿用 `didFinishOnboarding`，升级无需重新完成引导。

| 页面 | 左滑或主按钮 | 右滑或返回 |
| --- | --- | --- |
| 从一首歌开始 | 进入第二页 | 留在首页 |
| 补全专辑信息 | 仅在尚未决定时请求 MusicKit 授权，随后进入第三页 | 回到第一页 |
| 通过 Wi-Fi 传歌 | 用 Bonjour 检查本地网络访问，随后结束引导 | 回到第二页 |

[权限处理](Sources/Services/OnboardingPermissions.swift)只在确认成功时显示绿色对号。拒绝、受限或无法确认时继续。网络检查短暂发布并查找随机命名的 `_mustag-check._tcp` 服务，不接受连接，不传输音乐。

## 调试与发布验证

- Debug 在设置的“Pro 状态调试”选择“跟随 StoreKit”“强制免费版”或“强制 Pro 版”。辅助功能大字号时使用右上角瓢虫按钮。强制模式只覆盖本机功能限制，购买和恢复仍会调用商店。验证交易前切回“跟随 StoreKit”。Release 不包含调试入口。
- 普通 UI 测试使用本地替身。`testStoreKitLifetimePurchaseRelaunchRestoreAndRefund` 单独启动 Xcode 的 StoreKit 测试会话，以本地测试价格验证购买、重启、恢复、退款及“购买前询问”获批后的自动解锁。测试商品不会编入正式应用。
- `testStoreKitRetryAfterPendingRequestWithoutApprovalUpdate` 移除本地待批准请求，验证没有获批通知、恢复无权益时可以重新购买，再批准第二次请求。Xcode 27.3 本地拒绝接口曾返回已验证的购买交易，此用例不代替真实沙盒拒绝测试。
- 发布前用真实沙盒账户确认商品可售、购买、取消、待批准、拒绝后不重启即可重新申请、获批、退款、重装及跨设备恢复。用旧版已购账户升级，确认原 Apple 购买自动生效。手动授予且没有 Apple 交易的权益无法通过 StoreKit 还原。
- 核对 App Store Connect 沙盒与正式服务器通知地址、旧服务的购买凭据和历史数据保留设置。旧版仍在使用时评估影响后再停用。同步发布中英文隐私政策并核对 App 隐私申报。真机检查 Apple Music 和本地网络的允许、拒绝与重新开启。
