import React from "react";
import { AbsoluteFill, interpolate, spring, useCurrentFrame, useVideoConfig } from "remotion";
import { colors, font } from "../theme";

// Close: wordmark + tagline + CTA.
export const SceneClose: React.FC = () => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const s = spring({ frame, fps, config: { damping: 13 } });
  const tagOpacity = interpolate(frame, [22, 42], [0, 1], {
    extrapolateLeft: "clamp",
    extrapolateRight: "clamp",
  });

  return (
    <AbsoluteFill style={{ background: colors.bg }}>
      <AbsoluteFill style={{ background: `radial-gradient(circle at 50% 45%, #12181C, ${colors.bgDeep})` }} />

      {/* logo + wordmark, spring-scaled together */}
      <div
        style={{
          position: "absolute",
          top: 700,
          left: "50%",
          transform: `translateX(-50%) scale(${s})`,
          display: "flex",
          flexDirection: "column",
          alignItems: "center",
        }}
      >
        <div style={{ fontSize: 130 }}>🍽️</div>
        <div style={{ marginTop: 24, fontFamily: font, fontSize: 88, fontWeight: 800, color: colors.text, letterSpacing: -1, whiteSpace: "nowrap" }}>
          Viz<span style={{ color: colors.green }}>Nutrition</span>
        </div>
      </div>

      {/* tagline */}
      <div
        style={{
          position: "absolute",
          top: 1120,
          left: 0,
          right: 0,
          textAlign: "center",
          fontFamily: font,
          fontSize: 46,
          fontWeight: 600,
          color: colors.textDim,
          opacity: tagOpacity,
        }}
      >
        Track what you actually eat.
      </div>
    </AbsoluteFill>
  );
};
