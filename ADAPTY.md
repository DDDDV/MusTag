# MusTag Pro 联调

Debug 版在「设置 → MusTag Pro」展示 Adapty Paywall Builder 的购买页。测试范围包括永久买断、恢复购买和状态更新。当前所有编辑功能均免费。Release 和使用 Release 归档的 TestFlight 版本不初始化 SDK，也不显示 Pro 入口。

## 本机配置

Xcode 通过 Swift Package Manager 解析 [AdaptySDK-iOS 4.8.0](https://github.com/adaptyteam/AdaptySDK-iOS/tree/4.8.0)。主应用只选择 `Adapty` 和 `AdaptyUI` 两个产品。工程声明在 [project.yml](project.yml)，版本和提交号在 [Package.resolved](MusTag.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved)。

将 Adapty 应用的 **Public SDK Key** 放入 Git 忽略的 `Config/Secrets.Adapty.xcconfig`。下面的占位符需要替换。后两项在 [Debug 配置](Config/Adapty.debug.xcconfig) 中已有默认值，后台使用其他 ID 时才需要覆盖。

```xcconfig
ADAPTY_PUBLIC_SDK_KEY = <Public SDK Key>
ADAPTY_PLACEMENT_ID = default
ADAPTY_ACCESS_LEVEL_ID = mustag_pro
```

只填入客户端公钥。私有 API Key、App Store Connect 凭据和 Apple 的 `.p8` 文件都保留在服务端。Debug 构建会把这些公开配置写进应用的 Info.plist。修改后重新构建。缺少公钥、ID 为空或公钥格式无效时，设置页隐藏 Pro 入口。

## 后台配置

MusTag 的 [MusTag Pro Lifetime 付费墙](https://app.adapty.io/apps/c3bfb0e5/flows/ec54317b-ba9f-4c33-8ab1-820ef838d4c9/metrics) 已发布。[Placement 列表](https://app.adapty.io/apps/c3bfb0e5/placements) 中的 `default` 使用 Flow 类型，默认受众直接进入该页面。页面支持简体中文和英文，价格取自 StoreKit，只有一个[永久买断商品](https://app.adapty.io/apps/c3bfb0e5/products/6db27c46-ec28-4798-881c-58c07108f968)。当前文案用于测试，正式开放前需按实际权益调整。

| 项目 | 预期值 |
| --- | --- |
| Bundle ID | `app.mustag` |
| App Store 商品 ID | `app.mustag.pro.lifetime` |
| App Store 商品类型 | 非消耗型（Non-Consumable） |
| Adapty 购买期限 | Lifetime |
| Access Level ID | `mustag_pro` |
| Placement ID | `default` |

### 迁移或重建时核对

1. 在 [Adapty 的 App Store 集成](https://adapty.io/docs/initial_ios)中核对 Apple 应用和内购凭据。在 App Store Connect 创建或沿用上表的非消耗型商品，配置价格、本地化和销售地区。已有服务器通知接收地址时，先规划现有接收方的转发和切换。
2. 在 Adapty 建立或选择对应的访问级别。[关联苹果商品](https://adapty.io/docs/create-product)时选择 **Lifetime** 并授予该访问级别。Adapty 的 Non-subscription 类型不会授予访问级别。
3. 用 [Flow & Paywall Builder](https://adapty.io/docs/ios-quickstart-paywalls) 创建并发布付费墙。只关联上述买断商品，使用商店本地化价格和原生购买操作，放置恢复购买及关闭按钮。建议中英文都写明一次买断、当前测试范围和现有功能免费。
4. [创建或打开 Placement](https://adapty.io/docs/create-placement)，将发布的内容分配给默认受众并保存发布。客户端按 Placement ID 获取页面。付费墙名称和访问级别 ID 都不能代替 Placement ID。

## 在模拟器或真机验证

- 从 Xcode 运行 Debug。应用启动时先激活 Adapty，成功后激活 AdaptyUI。前台刷新和 Profile 更新流使用同一个核心激活结果。Debug 使用详细日志，关闭 IDFA、IP 地址收集及 Adapty Attribution。分享调试日志前请清除标识符和请求头。
- 打开设置时，应用为尚未购买的用户预加载付费墙。点击「MusTag Pro」后，页面准备好才进入。等待超过 200 毫秒时，设置行显示进度。离开设置会取消本次跳转。连续打开两次，每次都应直接看到 Builder 页面。
- 看到“未找到展示位置”时，在同一公钥对应的应用下核对 Placement ID、发布状态和默认受众。商品校验失败时核对商品 ID、Lifetime、访问级别和 App Store 返回的价格。网络或页面异常时可重试，也可以在状态页单独恢复购买。
- 按 [Apple 沙盒测试步骤](https://adapty.io/docs/test-purchases-in-sandbox)在开发签名设备上使用沙盒账户，Scheme 的 StoreKit Configuration 保持 None。依次验证取消、购买成功、等待批准、恢复、重启、重装和退款。Adapty 的 [iOS 测试说明](https://adapty.io/docs/app-store-test)也介绍了 Xcode 本地 StoreKit 测试。
- 页面交由 AdaptyUI 处理交易。应用只在指定 Access Level 有效且未退款、对应商品具备有效 Apple 沙盒 Lifetime 记录时显示「已开通永久版」。Adapty 将 Lifetime 记录放在 `profile.subscriptions` 中。确认前不重复展示购买页。旧测试商店的模拟记录不会成为 Apple 沙盒交易。
- 常规自动化测试使用离线数据。单元测试覆盖沙盒权益、退款、状态竞争和加载失败。UI 测试使用 `--ui-testing` 跳过 SDK，验证买断结果、恢复入口和许可。验证已发布的付费墙时，需移除该启动参数。

### 本次联调结果

在 iPhone 18 Pro 模拟器（iOS 27.2）中，移除 `--ui-testing` 后，Debug 版成功获取已发布的 `default`。中英文页面均显示商店返回的 `US$4.99`。关闭按钮可返回设置页，无购买记录时恢复购买会显示相应提示。点击买断后出现 Apple 账户登录框，取消后可继续操作。

另用 Xcode StoreKitTest 临时替换商店价格，确认页面随商品价格更新。模拟买断成功后，应用收到回调并等待权益确认。本地模拟交易没有对应的 Apple 沙盒记录，恢复后也不会开通 Pro。要验证真实沙盒的权益发放、跨设备恢复和退款，仍需用沙盒测试账户完成交易。

正式开放前需确定 Pro 功能、正式交易的权益校验、隐私披露和历史购买恢复策略。当前的 Debug 沙盒校验只接受测试交易。
