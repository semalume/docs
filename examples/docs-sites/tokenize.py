import semalume_py

with open("build/artifacts/languages/json/json.parg.json", encoding="utf-8") as handle:
    grammar = handle.read()
with open("build/artifacts/languages/json/json.smls.json", encoding="utf-8") as handle:
    semantics = handle.read()
with open("build/artifacts/themes/github.smlt.json", encoding="utf-8") as handle:
    theme = handle.read()

runtime = semalume_py.Runtime(grammar, semantics)
stream = runtime.tokenize('{"a": [1, true]}')
html = runtime.render_html('{"a": 1}', theme)
print(stream.language, len(stream.tokens))
print(html)
