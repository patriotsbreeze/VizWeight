import React, { useMemo } from "react";
import { interpolate, random, useCurrentFrame } from "remotion";
import { colors } from "../theme";

type Pt = { x: number; y: number; r: number; order: number; z: number };

// A LiDAR-style point field over a plate. Points reveal progressively
// (`progress` 0..1 = accumulation sweep) and twinkle after appearing.
export const PointCloud: React.FC<{
  count?: number;
  progress: number; // 0..1 accumulation
  width: number;
  height: number;
}> = ({ count = 900, progress, width, height }) => {
  const frame = useCurrentFrame();

  const pts = useMemo<Pt[]>(() => {
    const arr: Pt[] = [];
    const cx = width / 2;
    const cy = height * 0.52;
    // three food mounds + plate ring
    const mounds = [
      { x: cx - width * 0.16, y: cy, rx: width * 0.14, ry: height * 0.09 },
      { x: cx + width * 0.15, y: cy - height * 0.02, rx: width * 0.12, ry: height * 0.08 },
      { x: cx + width * 0.02, y: cy + height * 0.05, rx: width * 0.11, ry: height * 0.07 },
    ];
    for (let i = 0; i < count; i++) {
      const seed = `p${i}`;
      const pick = random(seed + "m");
      let x: number, y: number, z: number;
      if (pick < 0.78) {
        const m = mounds[Math.floor(random(seed + "wm") * mounds.length)];
        const a = random(seed + "a") * Math.PI * 2;
        const rr = Math.sqrt(random(seed + "r"));
        x = m.x + Math.cos(a) * m.rx * rr;
        y = m.y + Math.sin(a) * m.ry * rr;
        z = 1 - rr; // center of mound = higher
      } else {
        // plate ring
        const a = random(seed + "pa") * Math.PI * 2;
        const rr = 0.82 + random(seed + "pr") * 0.2;
        x = cx + Math.cos(a) * width * 0.34 * rr;
        y = cy + Math.sin(a) * height * 0.15 * rr;
        z = 0;
      }
      arr.push({
        x,
        y,
        r: 2.2 + random(seed + "sz") * 2.6,
        order: random(seed + "o"),
        z,
      });
    }
    return arr.sort((a, b) => a.order - b.order);
  }, [count, width, height]);

  return (
    <svg
      width={width}
      height={height}
      style={{ position: "absolute", inset: 0 }}
    >
      {pts.map((p, i) => {
        const appear = p.order;
        if (progress < appear) return null;
        const age = (progress - appear) * 30 + frame * 0.06;
        const twinkle = 0.55 + 0.45 * Math.abs(Math.sin(age + i));
        // higher points (z) skew green->white for a depth feel
        const col = p.z > 0.55 ? "#B9FFD6" : colors.green;
        const justBorn = interpolate(progress - appear, [0, 0.04], [0, 1], {
          extrapolateLeft: "clamp",
          extrapolateRight: "clamp",
        });
        return (
          <circle
            key={i}
            cx={p.x}
            cy={p.y}
            r={p.r * (0.6 + justBorn * 0.4)}
            fill={col}
            opacity={twinkle * (0.35 + p.z * 0.55) * justBorn}
          />
        );
      })}
    </svg>
  );
};

// A sweeping scan line that moves top->bottom to sell "capturing".
export const ScanLine: React.FC<{
  progress: number;
  width: number;
  height: number;
}> = ({ progress, width, height }) => {
  const y = interpolate(progress % 0.5, [0, 0.5], [height * 0.2, height * 0.85]);
  const op = interpolate(progress, [0, 0.1, 0.9, 1], [0, 0.9, 0.9, 0]);
  return (
    <div
      style={{
        position: "absolute",
        left: 0,
        top: y,
        width,
        height: 3,
        background: colors.green,
        boxShadow: `0 0 22px 6px ${colors.green}`,
        opacity: op,
      }}
    />
  );
};
