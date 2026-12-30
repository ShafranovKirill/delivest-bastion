"""Run from bastion/. The build uses only committed outputs."""
from pathlib import Path
from subprocess import check_output

revision = "711005fe53a45a8bc8f822776819ea70582a414f"


def source(path):
    return check_output(["git", "-C", "../../delivest/server", "show", f"{revision}:{path}"])


css = source("assets/css/staff_theme.css").decode()
palette, rest = css.split("/* The shell has legacy", 1)
assert palette.count("--staff-page:") == 2
Path("assets/css/theme.css").write_text(f"/* Delivest server {revision}, docs/shell/import.py */\n" + palette.rstrip() + "\n")
for name in ["InterVariable.woff2", "OFL-Inter.txt"]:
    path = Path("priv/static/fonts", name)
    path.parent.mkdir(exist_ok=True)
    path.write_bytes(source(path))
