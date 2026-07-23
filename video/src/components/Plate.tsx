import React from "react";
import { colors } from "../theme";

// Food layout in fractional coords relative to a given box.
// Reused by Plate (drawing), FoodLabel (boxes) and PointCloud alignment.
export const FOODS = [
  { key: "mango", label: "Mango", color: colors.amber, cx: 0.34, cy: 0.5, rx: 0.15, ry: 0.11 },
  { key: "rice", label: "Rice", color: "#EFEFE6", cx: 0.66, cy: 0.46, rx: 0.14, ry: 0.1 },
  { key: "chicken", label: "Chicken", color: "#C98A5A", cx: 0.52, cy: 0.62, rx: 0.13, ry: 0.09 },
] as const;

// A top-down plate with three food blobs. Rendered as a base under scan/label overlays.
export const Plate: React.FC<{ width: number; height: number; dim?: number }> = ({
  width,
  height,
  dim = 1,
}) => {
  const cx = width / 2;
  const cy = height * 0.52;
  const plateRx = width * 0.42;
  const plateRy = height * 0.2;

  return (
    <svg width={width} height={height} style={{ position: "absolute", inset: 0 }}>
      <defs>
        <radialGradient id="plateG" cx="50%" cy="45%" r="65%">
          <stop offset="0%" stopColor="#2A2A36" />
          <stop offset="80%" stopColor="#1A1A22" />
          <stop offset="100%" stopColor="#101018" />
        </radialGradient>
      </defs>
      {/* plate */}
      <ellipse cx={cx} cy={cy} rx={plateRx} ry={plateRy} fill="url(#plateG)" stroke={colors.border} strokeWidth={3} opacity={dim} />
      <ellipse cx={cx} cy={cy} rx={plateRx * 0.82} ry={plateRy * 0.8} fill="none" stroke="#2E2E3A" strokeWidth={2} opacity={dim} />
      {/* foods */}
      {FOODS.map((f) => {
        const fx = width * f.cx;
        const fy = height * f.cy;
        const rx = width * f.rx;
        const ry = height * f.ry;
        return (
          <g key={f.key} opacity={dim}>
            <ellipse cx={fx} cy={fy + ry * 0.35} rx={rx} ry={ry * 0.6} fill="#000" opacity={0.35} />
            <ellipse cx={fx} cy={fy} rx={rx} ry={ry} fill={f.color} />
            <ellipse cx={fx - rx * 0.25} cy={fy - ry * 0.3} rx={rx * 0.45} ry={ry * 0.4} fill="#fff" opacity={0.18} />
          </g>
        );
      })}
    </svg>
  );
};
