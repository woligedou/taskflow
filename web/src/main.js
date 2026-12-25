import { createApp } from "vue";
import ElementPlus from "element-plus";
import "element-plus/dist/index.css";
import App from "./App.vue";
import "./style.css";
import "./design-system.css";
import "./workspace-layout.css";
import "./effects/feelcurve.css";
import { vPillGlider } from "./effects/pillGlider.js";
import { vSpotlight } from "./effects/spotlight.js";
import { initButtonPhysics } from "./effects/buttonPhysics.js";

const app = createApp(App);
app.use(ElementPlus);
app.directive("pill-glider", vPillGlider);
app.directive("spotlight", vSpotlight);
app.mount("#app");
initButtonPhysics();
