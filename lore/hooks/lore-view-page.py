"""lore view (#821): write the offline HTML page from the index (graph.tsv) and the note texts.

Usage: lore-view-page.py <graph.tsv> <template.html> <out.html> <cold yes|no>

The index decides everything about structure: nodes, the cold flag, edges and broken links come
from the bash functions that built it. This script only reads the TSV, embeds the text of each
note and fills the template. No dependency outside the standard library.
"""
import json
import os
import sys

idx, tpl, out, cold = sys.argv[1:5]
vault, nodes, edges, broken = "", [], [], []
with open(idx, encoding="utf-8") as fh:
    for line in fh.read().split("\n"):
        f = line.split("\t")
        if f[0] == "V":
            vault = f[2]
        elif f[0] == "N":
            nodes.append({"id": f[1], "cold": f[2] == "1", "group": f[3], "type": f[4],
                          "title": f[5], "tags": f[6] if len(f) > 6 else ""})
        elif f[0] == "E":
            edges.append([f[1], f[2]])
        elif f[0] == "B":
            broken.append([f[1], f[3]])

texts = {}
for n in nodes:
    try:
        with open(os.path.join(vault, n["id"]), encoding="utf-8", errors="replace") as fh:
            texts[n["id"]] = fh.read(20000)
    except OSError:
        texts[n["id"]] = ""

data = {"vault": vault, "showCold": cold == "yes", "nodes": nodes, "edges": edges,
        "broken": broken, "texts": texts}
blob = json.dumps(data).replace("</", "<\\/").replace("<!--", "<\\u0021--")
with open(tpl, encoding="utf-8") as fh:
    html = fh.read()
os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
with open(out, "w", encoding="utf-8") as fh:
    fh.write(html.replace("/*DATA*/null", blob))
print(f"NODES={len(nodes)} EDGES={len(edges)} BROKEN={len(broken)}")
