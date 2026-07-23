import React from "react";
import { AbsoluteFill, interpolate, spring, useCurrentFrame, useVideoConfig } from "remotion";
import { colors, font } from "../theme";
import { Caption } from "../components/Caption";

// Turn: wordmark + logo mark resolve; states the promise.
export const SceneTurn: React.FC = () => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const s = spring({ frame, fps, config: { damping: 12, mass: 0.8 } });
  const ringDraw = interpolate(frame, [0, 40], [0, 1], { extrapolateRight: "clamp" });
  const c = 2 * Math.PI * 120;
  const wordOpacity = interpolate(frame, [24, 44], [0, 1], {
    extrapolateLeft: "clamp",
    extrapolateRight: "clamp",
  });

  return (
    <AbsoluteFill style={{ background: colors.bg }}>
      <AbsoluteFill style={{ background: `radial-gradient(circle at 50% 42%, #12161A, ${colors.bgDeep})` }} />

      {/* logo mark: a green ring being "scanned" closed */}
      <div
        style={{
          position: "absolute",
          top: 640,
          left: "50%",
          transform: `translateX(-50%) scale(${s})`,
          width: 320,
          height: 320,
        }}
      >
        <svg width={320} height={320} style={{ transform: "rotate(-90deg)" }}>
          <circle cx={160} cy={160} r={120} fill="none" stroke={colors.border} strokeWidth={10} />
          <circle
            cx={160}
            cy={160}
            r={120}
            fill="none"
            stroke={colors.green}
            strokeWidth={10}
            strokeLinecap="round"
            strokeDasharray={c}
            strokeDashoffset={c * (1 - ringDraw)}
            style={{ filter: `drop-shadow(0 0 14px ${colors.green})` }}
          />
        </svg>
        <div style={{ position: "absolute", inset: 0, display: "flex", alignItems: "center", justifyContent: "center", fontSize: 96 }}>
          🍽️
        </div>
      </div>

      {/* wordmark */}
      <div
        style={{
          position: "absolute",
          top: 1030,
          left: 0,
          right: 0,
          textAlign: "center",
          fontFamily: font,
          fontSize: 80,
          fontWeight: 800,
          color: colors.text,
          letterSpacing: -1,
          opacity: wordOpacity,
        }}
      >
        Viz<span style={{ color: colors.green }}>Nutrition</span>
      </div>

      <Caption text="It measures them." highlight={["measures"]} delay={34} bottom={360} />
    </AbsoluteFill>
  );
};
