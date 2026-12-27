# MusTag 引导与 Pro 联调

Debug 和 Release 使用同一个非消耗型商品。免费与付费功能见 [MusTag Pro](README.md#mustag-pro)。设置首页和受限操作共用一份权益状态。取消、等待批准、未确认的购买均不放行，收到退款或失效的 Profile 后再次限制 Pro 操作。自动备份不受影响。旧的重命名偏好保留，未解锁期间按原文件名保存。

## 本机配置

Xcode 通过 Swift Package Manager 解析 [AdaptySDK-iOS 4.8.0](https://github.com/adaptyteam/AdaptySDK-iOS/tree/4.8.0)。主应用只选择 `Adapty` 和 `AdaptyUI` 两个产品。工程声明在 [project.yml](project.yml)，版本和提交号在 [Package.resolved](MusTag.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved)。

将 Adapty 应用的 **Public SDK Key** 放入 Git 忽略的 `Config/Secrets.Adapty.xcconfig`。下面的占位符需要替换。后两项在 [共享配置](Config/Adapty.xcconfig) 中已有默认值，后台使用其他 ID 时才需要覆盖。

```xcconfig
ADAPTY_PUBLIC_SDK_KEY = <Public SDK Key>
ADAPTY_PLACEMENT_ID = default
ADAPTY_ACCESS_LEVEL_ID = mustag_pro
```

只填入客户端公钥。私有 API Key、App Store Connect 凭据和 Apple 的 `.p8` 文件都保留在服务端。两种构建都会把这些公开配置写进应用的 Info.plist。修改后重新构建。缺少公钥、ID 为空或公钥格式无效时，设置页隐藏 Pro 入口，受限操作会显示当前版本暂不支持购买。归档前要核对配置。

## 首次启动引导

[MusTag Onboarding](https://app.adapty.io/flows/c94f4d28-ec8c-4c8c-83b4-e5a301327c75/builder) 使用独立的 [`onboarding` 展示位置](https://app.adapty.io/placements/flows/01532fa7-03b9-4dc4-9c46-f51109886f14)，不绑定商品。`default` 继续用于 Pro。只有资料库读取成功、此前没有索引、没有内容或维护警告且尚未完成引导时才加载。本地过渡画面和所有 Builder 引导页均不显示“跳过”按钮。完成引导、加载失败或加载超出 7 秒时进入资料库，记录本机完成状态。未配置 SDK 时直接进入资料库。

引导只使用默认受众。SDK 激活后，客户端在初始化 AdaptyUI 的同时调用 `getFlowForDefaultAudience` 获取引导，优先复用已有缓存，无需等待用户分群或 StoreKit 环境判断。若要按受众展示不同引导，需先调整 [AdaptyClient](Sources/Services/AdaptyClient.swift) 中的引导请求。

加载时先显示本地星光图标、首屏标题和副标题，超过 2 秒才在右上角显示进度。配置就绪后立即展示 Builder 页面。修改首屏时，同步核对 [OnboardingView](Sources/Views/OnboardingView.swift) 的预留空间和 [GuideCard.first](Sources/Views/OnboardingElements.swift) 的中英文文案。

### 动画版 Builder 配置

动画配置已发布到原 MusTag Onboarding。[AdaptyClient](Sources/Services/AdaptyClient.swift) 只为引导注册[自定义元素](https://adapty.io/docs/ios-flow-custom-elements)。每个 Flow 实例独立记录上次显示的页面。Builder 继续管理三页、导航、按钮、权限和中英文文本。动效由客户端的 [OnboardingElements](Sources/Views/OnboardingElements.swift) 渲染，回退到旧配置时仍按原布局显示。

- 三页的自定义元素 ID 依次为 `identify`、`album` 和 `transfer`。每页正文使用 `mustag_guide`，高度随内容变化。开启 `title` 和 `detail` 两个文本字段的本地化。下方的 `mustag_steps` 使用相同页面 ID，高 8 pt。底部主按钮最大宽度 220 pt，高 56 pt。
- 前进动作及权限回调中的页面转场设为 None，避免整页位移。客户端在图标原位完成收拢和展开，文案按方向横滑，页码随之切换。开启“减弱动态效果”后直接显示目标状态。
- Builder 画布和未注册自定义元素的客户端使用静态后备内容。修改文字时同步更新后备标题和说明。按钮放在自定义元素外，以便两种显示方式都能触发相同的操作。

| 页面 | 左滑或点底部主按钮 | 右滑或点“返回” |
| --- | --- | --- |
| 从一首歌开始 | 进入第二页，不申请权限 | 无 |
| 补全专辑信息 | 发出 `requestPermission`，类型为 `music`。仅在尚未决定时请求 MusicKit 授权，随后进入第三页 | 回到第一页 |
| 通过 Wi-Fi 传歌 | 发出 `requestPermission`，类型为 `local_network`。用 Bonjour 检查本地网络访问，随后结束引导 | 回到第二页 |

动画版前两页的主按钮为“继续”，末页为“开始使用”。引导加载完成后，左滑与当前页主按钮执行相同的操作。右滑仅返回上一页，不申请权限。首页右滑、纵向滚动、短拖和授权期间的滑动不会翻页。

MusTag Onboarding 在 Builder 中使用两个由应用设置的布尔变量 `swipeNext` 和 `swipeBack`，初始值均为 `false`。客户端每次通过 `sendAppMessage` 仅将对应变量设为 `true`。维护时请让三页的 `swipeNext` 交互与各自的主按钮保持一致，包括权限类型和回调动作。后两页的 `swipeBack` 使用 `navigateBack`。不支持手势的旧版客户端仍可使用按钮。

第二、三页的左滑和主按钮都等候 `requestPermission` 返回后再执行 `onResult.response`。客户端在确认可用后显示绿色对号，再向 Adapty 返回结果。拒绝、受限或无法确认时直接继续。系统用途说明位于中英文 `InfoPlist.strings`。

本地网络检查短暂发布并查找使用随机名称的 `_mustag-check._tcp` 服务，不接受连接，不传输音乐，检查结束即停止。没有发现服务时不显示成功，也不把结果保存为系统拒绝。修改 Builder 底部按钮尺寸时，请同步检查 [OnboardingView](Sources/Views/OnboardingView.swift) 的反馈位置。按 [Apple 本地网络隐私说明](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy) 在真机分别复测首次允许、拒绝和从系统设置重新开启。

## 后台配置

MusTag 的 [MusTag Pro Lifetime 付费墙](https://app.adapty.io/apps/c3bfb0e5/flows/ec54317b-ba9f-4c33-8ab1-820ef838d4c9/metrics) 已发布。[Placement 列表](https://app.adapty.io/apps/c3bfb0e5/placements) 中的 `default` 使用 Flow 类型，默认受众直接进入该页面。页面支持简体中文和英文，价格取自 StoreKit，只有一个[永久买断商品](https://app.adapty.io/apps/c3bfb0e5/products/6db27c46-ec28-4798-881c-58c07108f968)。已发布的 Version 2 移除了测试文案，Version 1 保留在版本历史中。后续请在 Builder 中维护权益说明、插画、图标和底部操作区。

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
3. 用 [Flow & Paywall Builder](https://adapty.io/docs/ios-quickstart-paywalls) 创建并发布付费墙。只关联上述买断商品，保留购买按钮中的商品价格变量、原生购买和恢复购买操作。应用的导航栏提供返回或关闭按钮。
4. [创建或打开 Placement](https://adapty.io/docs/create-placement)，将发布的内容分配给默认受众并保存发布。客户端按 Placement ID 获取页面。付费墙名称和访问级别 ID 都不能代替 Placement ID。

## 付费页与权益校验

- 应用通过 `AdaptyFlowView` 展示 Builder 页面，由 AdaptyUI 记录展示并发起购买，无需 Remote Config 开关。缺少布局或价格、商品不符合要求或加载失败时，显示状态页，可重试或单独恢复购买。
- 在 Builder 保留由应用设置的字符串变量 `entry`。设置页预加载时传入 `settings`。受限操作分别传入 `batchEdit`、`batchSave`、`batchShare`、`rename` 或 `restore`，由同一页面的条件文本选择对应的本地化标题。新增语言时需覆盖所有分支和默认标题。
- Builder 使用固定字号。客户端在系统字号较大时根据可用宽高重新排版并放大页面，最多放大到 1.6 倍。修改底部操作区时请复测小窗口中的滚动和按钮可达性。
- 购买、恢复购买、前台刷新和 Profile 更新共用校验。指定 Access Level 和 `profile.subscriptions` 中的商品记录必须同为 Apple App Store 的有效永久权益，商品 ID 一致，未退款且无到期日。Debug 只接受沙盒记录。Release 在 StoreKit 验证的应用交易属于沙盒时接受沙盒记录，其他情况只接受正式记录。
- 应用关闭 IDFA、IP 地址收集及 Adapty Attribution，只有 Debug 开启详细日志。分享调试日志前请清除标识符和请求头。

## 真机调试 Pro 状态

使用 Debug 构建正常启动，移除 `--ui-testing`。在「设置 → Pro 状态调试」选择模式。使用辅助功能大字号时，点设置页右上角的瓢虫按钮。切换立即生效，保留当前音乐库、草稿和重命名偏好。本机记住上次选择，Release 不包含调试入口，也不读取该选项。

- **跟随 Adapty**（默认）使用最新的实际权益。验证购买、恢复或退款前选回此项。
- **强制免费版** 即使已买断也会限制 Pro 操作，并通过原有 Adapty 配置加载付费墙。
- **强制 Pro 版** 直接开放本机 Pro 功能，无需购买。

切换模式不会创建或清除交易。强制模式下仍接收 Adapty 更新，购买和恢复操作仍走沙盒，结果不会自动取消强制模式。

## 验证清单

1. Debug 下的 `--ui-testing` 仅使用本地模拟页面，跳过 SDK 和商店交易。默认模拟免费用户，`MUSTAG_UI_TEST_PRO=1` 模拟已解锁用户，状态仅在测试进程中生效。验收线上页面时移除此参数。
2. 免费用户可单曲匹配、预览、保存和分享。多曲匹配、批量保存和分享、两处重命名规则、从备份恢复都应触发购买页。关闭后保留草稿和选择，购买后仍需重新确认操作。
3. 进入设置时预加载商品，离开设置取消尚未完成的跳转。网络或页面异常可重试，也可以在状态页单独恢复购买。未找到展示位置时核对公钥、Placement ID、发布状态和默认受众。
4. 移除 UI 测试参数，按 [沙盒测试步骤](https://adapty.io/docs/test-purchases-in-sandbox)使用沙盒测试账户验证取消、购买成功、等待批准、恢复、重启、重装和退款。确认 TestFlight 交易环境、正式商品可售状态、隐私披露和既有用户的权益安排后再发布。
5. 在尚未授权的新设备上加载线上引导。首页左滑进入第二页，第二页左滑应先请求音乐访问权限，再进入第三页。右滑返回后点“继续”，确认不会重复弹出已答复的音乐权限提示。第三页左滑应检查本地网络权限并结束引导。从主按钮上起滑时，同一手势只执行一次操作。以实际客户端核对图标变形、文案方向、页码和授权反馈位置。

### 历史联调结果（原 Debug Builder 页面）

在 iPhone 18 Pro 模拟器（iOS 27.2）中，移除 `--ui-testing` 后，Debug 版成功获取已发布的 `default`。中英文页面均显示商店返回的 `US$4.99`。关闭按钮可返回设置页，无购买记录时恢复购买会显示相应提示。点击买断后出现 Apple 账户登录框，取消后可继续操作。

另用 Xcode StoreKitTest 临时替换商店价格，确认页面随商品价格更新。模拟买断成功后，应用收到回调并等待权益确认。本地模拟交易没有对应的 Apple 沙盒记录，恢复后也不会开通 Pro。要验证真实沙盒的权益发放、跨设备恢复和退款，仍需用沙盒测试账户完成交易。
