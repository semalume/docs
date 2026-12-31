import { createRuntime } from "semalume/web.mjs";

const loadText = (url) => fetch(url).then((response) => response.text());

const [grammar, classification, theme] = await Promise.all([
  loadText("/semalume/languages/json/json.parg.json"),
  loadText("/semalume/languages/json/json.smls.json"),
  loadText("/semalume/themes/github.smlt.json"),
]);

const runtime = await createRuntime(grammar, classification);
const html = runtime.renderHtml('{"a": [1, true]}', theme);
document.querySelector("#snippet").innerHTML = html;
