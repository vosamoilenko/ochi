import React from "react";
import ReactDOM from "react-dom/client";
import "./styles/tokens.css";
import { EyesIsland } from "./views/EyesIsland";
import { ShelfView } from "./views/ShelfView";
import { SettingsView } from "./views/SettingsView";
import { DrawOverlay } from "./views/DrawOverlay";
import { InputOverlay } from "./views/InputOverlay";
import { RegionPicker } from "./views/RegionPicker";
import { DictationPill } from "./views/DictationPill";
import { WelcomeView } from "./views/WelcomeView";

function AppRouter() {
  const params = new URLSearchParams(window.location.search);
  const view = params.get("view") ?? "settings";

  switch (view) {
    case "eyes":
      return <EyesIsland />;
    case "shelf":
      return <ShelfView />;
    case "draw":
      return <DrawOverlay />;
    case "overlay":
      return <InputOverlay />;
    case "picker":
      return <RegionPicker />;
    case "pill":
      return <DictationPill />;
    case "welcome":
      return <WelcomeView />;
    case "settings":
    default:
      return <SettingsView initialTab={params.get("tab") ?? "general"} />;
  }
}

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <AppRouter />
  </React.StrictMode>,
);
