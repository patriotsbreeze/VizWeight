import React from "react";
import { spring, useCurrentFrame, useVideoConfig } from "remotion";
import { colors, font } from "../theme";

// A bounding box + label chip that springs in over a food item.
export const FoodLabel: React.FC<{
  x: number;
  y: number;
  w: number;
  h: number;
  label: string;
  color?: string;
  delay?: number;
  confirmed?: boolean;
}> = ({ x, y, w, h, label, color = colors.green, delay = 0, confirmed }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const s = spring({ frame: frame - delay, fps, config: { damping: 14, mass: 0.6 } });

  if (frame < delay) return null;

  return (
    <div style={{ position: "absolute", left: x, top: y, transform: `scale(${s})`, transformOrigin: "top left" }}>
      <div
        style={{
          width: w,
          height: h,
          border: `3px solid ${color}`,
          borderRadius: 14,
          boxShadow: `0 0 24px ${color}66`,
        }}
      />
      <div
        style={{
          position: "absolute",
          top: -46,
          left: -3,
          display: "flex",
          alignItems: "center",
          gap: 8,
          background: colors.card,
          border: `1px solid ${color}`,
          borderRadius: 10,
          padding: "6px 14px",
          fontFamily: font,
          fontSize: 30,
          fontWeight: 700,
          color: colors.text,
          whiteSpace: "nowrap",
        }}
      >
        <span style={{ width: 12, height: 12, borderRadius: 6, background: color }} />
        {label}
        {confirmed && <span style={{ color: colors.green }}>✓</span>}
      </div>
    </div>
  );
};
