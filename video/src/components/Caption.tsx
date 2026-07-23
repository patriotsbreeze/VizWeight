import React from "react";
import { interpolate, spring, useCurrentFrame, useVideoConfig } from "remotion";
import { colors, font } from "../theme";

// Bottom caption band with a spring-in. `highlight` words render in green.
export const Caption: React.FC<{
  text: string;
  highlight?: string[];
  delay?: number;
  bottom?: number;
}> = ({ text, highlight = [], delay = 0, bottom = 190 }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();

  const s = spring({
    frame: frame - delay,
    fps,
    config: { damping: 200 },
  });
  const y = interpolate(s, [0, 1], [40, 0]);
  const opacity = interpolate(frame - delay, [0, 8], [0, 1], {
    extrapolateLeft: "clamp",
    extrapolateRight: "clamp",
  });

  const words = text.split(" ");

  return (
    <div
      style={{
        position: "absolute",
        bottom,
        left: 0,
        right: 0,
        display: "flex",
        justifyContent: "center",
        padding: "0 80px",
        opacity,
        transform: `translateY(${y}px)`,
      }}
    >
      <div
        style={{
          fontFamily: font,
          fontSize: 56,
          fontWeight: 700,
          lineHeight: 1.15,
          textAlign: "center",
          color: colors.text,
          textShadow: "0 2px 24px rgba(0,0,0,0.7)",
        }}
      >
        {words.map((w, i) => {
          const clean = w.replace(/[.,]/g, "");
          const hot = highlight.includes(clean);
          return (
            <span key={i} style={{ color: hot ? colors.green : colors.text }}>
              {w}
              {i < words.length - 1 ? " " : ""}
            </span>
          );
        })}
      </div>
    </div>
  );
};
