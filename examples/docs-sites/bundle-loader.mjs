import semalume from "semalume/web.mjs";

await semalume.init();
const { BundleLoader, RUNTIME_VERSION, Runtime, createBrowserStorage } = semalume;

const storage = createBrowserStorage();
const bundle = await BundleLoader.fromUrl(
  "https://www.semalume.org/data/bundles/1.0.0/semalume.bundle.json",
  { runtimeVersion: RUNTIME_VERSION, storage }
);

const handle = await bundle.loadLanguage("json");
const theme = await bundle.loadTheme("github");
const vocabulary = await bundle.loadVocabulary();

const html = handle.renderHtml('{"a": 1}', theme.text);
const css = Runtime.renderCss(theme.text, vocabulary.text);
document.querySelector("#snippet").innerHTML = html;
document.querySelector("#semalume-css").textContent = css;
