import React from "react";
import { interpolate, useCurrentFrame } from "remotion";
import { colors, font, fontMono } from "../theme";

// Animated donut ring that fills as `progress` goes 0..1.
export const MacroRing: React.FC<{
  size: number;
  stroke: number;
  color: string;
  fraction: number; // final fill fraction 0..1
  progress: number; // animation 0..1
  centerTop: string;
  centerBottom: string;
}> = ({ size, stroke, color, fraction, progress, centerTop, centerBottom }) => {
  const r = (size - stroke) / 2;
  const c = 2 * Math.PI * r;
  const fill = fraction * Math.min(1, progress);
  const offset = c * (1 - fill);

  return (
    <div style={{ position: "relative", width: size, height: size }}>
      <svg width={size} height={size} style={{ transform: "rotate(-90deg)" }}>
        <circle
          cx={size / 2}
          cy={size / 2}
          r={r}
          fill="none"
          stroke={colors.border}
          strokeWidth={stroke}
        />
        <circle
          cx={size / 2}
          cy={size / 2}
          r={r}
          fill="none"
          stroke={color}
          strokeWidth={stroke}
          strokeDasharray={c}
          strokeDashoffset={offset}
          strokeLinecap="round"
          style={{ filter: `drop-shadow(0 0 10px ${color}88)` }}
        />
      </svg>
      <div
        style={{
          position: "absolute",
          inset: 0,
          display: "flex",
          flexDirection: "column",
          alignItems: "center",
          justifyContent: "center",
          fontFamily: font,
        }}
      >
        <div style={{ fontFamily: fontMono, fontSize: size * 0.2, fontWeight: 800, color: colors.text }}>
          {centerTop}
        </div>
        <div style={{ fontSize: size * 0.075, color: colors.textDim, letterSpacing: 1 }}>
          {centerBottom}
        </div>
      </div>
    </div>
  );
};

// Count-up number helper.
export const CountUp: React.FC<{
  to: number;
  progress: number;
  suffix?: string;
}> = ({ to, progress, suffix = "" }) => {
  const v = Math.round(interpolate(Math.min(1, progress), [0, 1], [0, to]));
  return (
    <>
      {v}
      {suffix}
    </>
  );
};
