import React from "react";
import { AbsoluteFill, interpolate, random, useCurrentFrame } from "remotion";
import { colors, font, fontMono } from "../theme";
import { Plate } from "../components/Plate";
import { Caption } from "../components/Caption";

// Hook: a plate, with a calorie number that keeps changing (guessing).
export const SceneHook: React.FC = () => {
  const frame = useCurrentFrame();
  const plateW = 860;
  const plateH = 860;

  // guessed number flickers every ~6 frames
  const bucket = Math.floor(frame / 6);
  const guess = 300 + Math.floor(random("g" + bucket) * 700);

  const wobble = Math.sin(frame * 0.15) * 6;

  return (
    <AbsoluteFill style={{ background: colors.bg, justifyContent: "center", alignItems: "center" }}>
      <AbsoluteFill style={{ background: `radial-gradient(circle at 50% 40%, #14141C, ${colors.bgDeep})` }} />
      <div style={{ position: "relative", width: plateW, height: plateH, marginTop: -120 }}>
        <Plate width={plateW} height={plateH} />
        {/* floating guess */}
        <div
          style={{
            position: "absolute",
            top: 40 + wobble,
            left: 0,
            right: 0,
            textAlign: "center",
            fontFamily: fontMono,
            fontSize: 120,
            fontWeight: 800,
            color: colors.amber,
            textShadow: `0 0 40px ${colors.amber}55`,
          }}
        >
          {guess}
          <span style={{ fontFamily: font, fontSize: 46, color: colors.textDim, marginLeft: 12 }}>
            kcal?
          </span>
        </div>
        {/* big question mark */}
        <div
          style={{
            position: "absolute",
            top: 8,
            right: plateW * 0.16,
            fontFamily: font,
            fontSize: 90,
            color: colors.textDim,
            opacity: interpolate(frame, [0, 20], [0, 0.8], { extrapolateRight: "clamp" }),
          }}
        >
          ?
        </div>
      </div>
      <Caption text="Other apps guess your calories." highlight={["guess"]} delay={8} />
    </AbsoluteFill>
  );
};
