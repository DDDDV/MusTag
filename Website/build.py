"""Build a bilingual static site for Cloudflare Pages using Python's standard library."""
from html import escape
from html.parser import HTMLParser
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parent
ORIGIN = 'https://mustag.pages.dev'
SUPPORT_EMAIL = 'support@netmusicapp.com'
SUPPORT_LINK = f'<a href="mailto:{SUPPORT_EMAIL}">{SUPPORT_EMAIL}</a>'
OUTPUT = ROOT.parent / 'outputs' / 'mustag-pages.zip'
PAGES = {
    'index': ('音乐标签编辑器', 'Music tag editor'),
    'faq': ('常见问题', 'FAQ'),
    'support': ('技术支持', 'Support'),
    'privacy': ('隐私政策', 'Privacy Policy'),
    'terms': ('用户条款', 'Terms of Use'),
}
LANGUAGES = ('zh-Hans', 'en')
GLOBE = '''<svg width="17" height="17" viewBox="0 0 24 24" aria-hidden="true" fill="none"
 stroke="currentColor" stroke-width="1.7"><circle cx="12" cy="12" r="10"/>
 <ellipse cx="12" cy="12" rx="4.5" ry="10"/><path d="M2 12h20"/></svg>'''


def path(name, en):
    return ('/en/' if en else '/') + ('' if name == 'index' else name)


def page(name, en):
    lang, other = LANGUAGES[en], LANGUAGES[1-en]
    folder = 'en' if en else 'zh'
    title = PAGES[name][en]
    home = path('index', en)
    here, alternate = path(name, en), path(name, not en)
    raw = (ROOT / folder / (name + '.html')).read_text(encoding='utf-8')
    description, body = raw.strip().split('\n', 1)
    body = body.replace('{{support_email}}', SUPPORT_LINK)
    skip, menu, change = (('Skip to content', 'Navigation', '简体中文') if en else
                          ('跳至正文', '导航', 'English'))

    def link(key):
        current = ' aria-current="page"' if name == key else ''
        return f'<a href="{path(key, en)}"{current}>{PAGES[key][en]}</a>'

    if name != 'index':
        date = ''
        if name in ('terms', 'privacy'):
            label = 'Effective December 30, 2026' if en else '生效日期　2026 年 12 月 30 日'
            date = f'<time datetime="2026-12-30">{label}</time>'
        body = f'''<article class="reader">
          <header><h1>{title}</h1>{date}<p>{escape(description)}</p></header>
          {body}
        </article>'''
    return f'''<!doctype html>
<html lang="{lang}">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="color-scheme" content="light dark">
  <title>MusTag · {title}</title>
  <meta name="description" content="{escape(description)}">
  <link rel="canonical" href="{ORIGIN}{here}">
  <link rel="alternate" hreflang="{other}" href="{ORIGIN}{alternate}">
  <link rel="alternate" hreflang="{lang}" href="{ORIGIN}{here}">
  <link rel="icon" href="/icon.png">
  <link rel="apple-touch-icon" href="/icon.png">
  <link rel="stylesheet" href="/style.css">
</head>
<body>
  <a class="skip" href="#main">{skip}</a>
  <header class="wrap top">
    <a class="brand" href="{home}"><img src="/icon.png" width="36" height="36" alt="">MusTag</a>
    <nav aria-label="{menu}">{link('faq')}{link('support')}
      <a href="{alternate}" lang="{other}" hreflang="{other}">{GLOBE}{change}</a>
    </nav>
  </header>
  <main class="wrap" id="main">{body}</main>
  <footer class="wrap"><a href="{home}">MusTag</a>
    <div>{link('faq')}{link('support')}{link('privacy')}{link('terms')}</div>
  </footer>
</body>
</html>
'''


# Only these files enter the archive. Never package the working directory.
files = {
    'icon.png': (ROOT.parent / 'Sources/Assets.xcassets/AppIcon.appiconset/AppIcon.png').read_bytes(),
    'collection.png': (ROOT / 'assets/collection.png').read_bytes(),
    'collection-dark.png': (ROOT / 'assets/collection-dark.png').read_bytes(),
    'style.css': (ROOT / 'style.css').read_bytes(),
    '_headers': (ROOT / '_headers').read_bytes(),
    '404.html': (ROOT / '404.html').read_bytes(),
}
routes = {}
for english in (False, True):
    for key in PAGES:
        filename = ('en/' if english else '') + key + '.html'
        files[filename] = page(key, english).encode()
        routes[path(key, english)] = filename


class Audit(HTMLParser):
    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if 'id' in attrs:
            assert attrs['id'] not in ids, (filename, attrs['id'])
            ids.add(attrs['id'])
        for attr in ('src', 'srcset', 'href', 'for'):
            if attr in attrs:
                value = attrs[attr]
                if tag == 'a' and attr == 'href' and value == f'mailto:{SUPPORT_EMAIL}':
                    continue
                if attr == 'for' or value.startswith('#'):
                    fragments.add(value.lstrip('#'))
                elif not value.startswith('https://'):
                    target, _, anchor = value.partition('#')
                    assert target in routes or target.lstrip('/') in files, (filename, value)
                    if anchor:
                        assert target in routes, (filename, value)
                        page_anchors.append((filename, routes[target], anchor))


page_anchors = []
ids_by_file = {}
for filename in [*routes.values(), '404.html']:
    ids, fragments = set(), set()
    html = files[filename].decode()
    Audit().feed(html)
    ids_by_file[filename] = ids
    assert fragments <= ids, (filename, fragments - ids)
    assert html.count('<h1>') == 1, filename
    expected_links = 1 if Path(filename).stem in ('support', 'privacy') else 0
    assert html.count(SUPPORT_LINK) == expected_links, filename
    assert '@' not in html.replace(SUPPORT_LINK, ''), filename
for source, target, anchor in page_anchors:
    assert anchor in ids_by_file[target], (source, target, anchor)
OUTPUT.parent.mkdir(exist_ok=True)
with ZipFile(OUTPUT, 'w', ZIP_DEFLATED) as archive:
    for filename, data in files.items():
        archive.writestr(filename, data)
print(f'{len(files)} files → {OUTPUT}')
