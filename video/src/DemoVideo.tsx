import React from "react";
import { AbsoluteFill, Series } from "remotion";
import { colors, sec, SCENES } from "./theme";
import { SceneHook } from "./scenes/SceneHook";
import { SceneTurn } from "./scenes/SceneTurn";
import { SceneScan } from "./scenes/SceneScan";
import { SceneIdentify } from "./scenes/SceneIdentify";
import { SceneWeigh } from "./scenes/SceneWeigh";
import { SceneResults } from "./scenes/SceneResults";
import { SceneClose } from "./scenes/SceneClose";

// Crossfade transition wrapper via Series with a couple frames overlap feel.
export const DemoVideo: React.FC = () => {
  return (
    <AbsoluteFill style={{ background: colors.bg }}>
      <Series>
        <Series.Sequence durationInFrames={sec(SCENES.hook)}>
          <SceneHook />
        </Series.Sequence>
        <Series.Sequence durationInFrames={sec(SCENES.turn)}>
          <SceneTurn />
        </Series.Sequence>
        <Series.Sequence durationInFrames={sec(SCENES.scan)}>
          <SceneScan />
        </Series.Sequence>
        <Series.Sequence durationInFrames={sec(SCENES.identify)}>
          <SceneIdentify />
        </Series.Sequence>
        <Series.Sequence durationInFrames={sec(SCENES.weigh)}>
          <SceneWeigh />
        </Series.Sequence>
        <Series.Sequence durationInFrames={sec(SCENES.results)}>
          <SceneResults />
        </Series.Sequence>
        <Series.Sequence durationInFrames={sec(SCENES.close)}>
          <SceneClose />
        </Series.Sequence>
      </Series>
    </AbsoluteFill>
  );
};
