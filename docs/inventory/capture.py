"""Render a reference specimen from the pinned server Git objects."""
from pathlib import Path
import subprocess as sp
import tempfile
import re
import json

out = Path(__file__).resolve().parent
repo = out.parents[2] / "delivest/server"

def read(path):
    return sp.check_output(["git", "-C", repo, "show", "711005fe:" + path])

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root / "InterVariable.woff2").write_bytes(read("priv/static/fonts/InterVariable.woff2"))
    css = "".join(read("assets/css/"+file).decode() for file in
                  re.findall(r'@import "./(staff_.*?\.css)"', read("assets/css/app.css").decode()))
    css = css.replace("/fonts/", "./")
    probe = read("docs/admin/stage-2-palette-probe.js").decode()
    names = json.loads(re.search(r"const names = (.*);",probe)[1].replace("'", '"'))
    roles = {}
    for mode, line in zip(["light","dark"], re.findall(r"tokens: (\[.*?\])",probe)):
        values = json.loads(line.replace("'", '"'))
        assert len(values)==len(names)==23
        roles[mode] = dict(zip(names,values))
        for name,value in roles[mode].items():
            assert f"--staff-{name}: {value};" in css
        page = root / "index.html"
        page.write_text(f'''<!doctype html><html data-staff-ui data-theme="{mode}">
<meta charset=utf-8><style>*{{box-sizing:border-box}}{css}
body{{margin:32px}}.staff-card{{padding:22px;border:1px solid var(--staff-line)}}
p{{color:var(--staff-help)}}.samples{{display:flex;gap:8px;margin-top:24px}}
.samples span{{padding:10px 14px;border:1px solid;border-radius:8px}}
</style><body class="foundation-shell"><h1>Обзор</h1>
<section class="staff-card"><h2>Состояние сервисов</h2><p>Последняя проверка в 14:02 МСК</p>
<div class="samples"><span class="staff-alert-success">Доступен</span>
<span class="staff-alert-warning">Нет метрик</span><span class="staff-alert-error">Ошибка</span></div></section>''')
        sp.run(["google-chrome","--headless","--disable-gpu","--no-first-run",
                "--user-data-dir="+tmp+"/profile","--window-size=600,340","--virtual-time-budget=1500",
                "--screenshot="+str(out/(mode+".png")),page.as_uri()],check=True)
    assert len(roles)==2
    (out/"roles.json").write_text(json.dumps(roles,indent=2)+"\n")
