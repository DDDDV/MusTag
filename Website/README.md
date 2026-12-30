# MusTag 官网

Cloudflare Pages 项目 `mustag` 使用直接上传。根路径是中文，英语页面在 `/en/`。两种语言都提供首页、`/faq`、`/support`、`/privacy` 和 `/terms`。

## 更新

1. 同步修改 `zh/` 和 `en/` 中的内容。每份 HTML 片段第一行是纯文本摘要，其余是正文。更新条款或政策时核对 `build.py` 中的生效日期。
2. 从仓库根目录运行 `/usr/bin/python3 Website/build.py`。脚本只依赖 Python 标准库，读取现有 App 图标和网站文件，检查站内链接、锚点并生成 `outputs/mustag-pages.zip`。
3. 经授权发布时，在 Cloudflare 的「Workers 和 Pages → mustag」新建部署，选择生产环境并上传该 ZIP。只上传这个包。仓库改动不会自动发布。
4. 核对生产域名 https://mustag.pages.dev/ 和中英文各页面，检查语言切换、FAQ 展开、支持目录及协议内容。

## 发布前核对

- 中英文技术支持页和隐私政策通过 `{{support_email}}` 引用 `build.py` 中的 `SUPPORT_EMAIL`。发布前核对邮箱链接并确认能正常收发邮件。
- 隐私说明需和实际发布的应用版本、引导和 StoreKit 购买流程、数据保留做法及 App Store 隐私申报同步。当前站点无访客统计脚本、上传表单或后端。
- 站点使用项目内的 App 图标和两张 MusTag 唱片插画。请勿将密钥、测试数据和项目配置加入发布包。
