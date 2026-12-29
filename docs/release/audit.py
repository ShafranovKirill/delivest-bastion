"""Run from bastion/. Expressions from tasks/bastion/audit.md."""
from pathlib import Path
import re

root = Path("lib/bastion_web")
patterns = [r"<button\b", r"\bbs-button\b", r"<\.input\b", r"<(?:input|select|textarea)\b", r"<table\b", r"<dialog\b", r"<h1\b"]
colors = r"#[\da-fA-F]{3,8}\b|\b(?:rgba?|hsla?|oklch)\("
files = sorted(p for folder in ("live", "components", "controllers")
               for p in (root / folder).rglob("*") if p.suffix in (".ex", ".heex"))
rows = {p: [len(re.findall(pattern, p.read_text())) for pattern in patterns] for p in files}
print("# Повторный аудит UI\n")
print(len(rows), "файлов. Учитываются определения, примеры и комментарии.\n")
print("| Файл | button | bs-button | .input | HTML поля | table | dialog | h1 |")
print("|---|---:|---:|---:|---:|---:|---:|---:|")
for p, counts in [("Всего", list(map(sum, zip(*rows.values())))), *rows.items()]:
    label = f"[{p.relative_to(root)}](../../bastion/{p})" if isinstance(p, Path) else p
    print("|", label, "|", " | ".join(map(str, counts)), "|")
print("\n## Цветовые литералы\n")
for css in sorted(Path("assets/css").glob("*.css")):
    print("-", css.name, "—", len(re.findall(colors, css.read_text())))
