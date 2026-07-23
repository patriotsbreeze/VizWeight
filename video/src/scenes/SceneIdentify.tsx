import React from "react";
import { AbsoluteFill, interpolate, useCurrentFrame } from "remotion";
import { colors, font } from "../theme";
import { PhoneFrame, StatusBar } from "../components/PhoneFrame";
import { Plate, FOODS } from "../components/Plate";
import { FoodLabel } from "../components/FoodLabel";
import { Caption } from "../components/Caption";

const PHONE_W = 680;
const SCREEN_W = PHONE_W - 28;
const SCREEN_H = Math.round(PHONE_W * 2.16) - 28;

// Identify: AI names each food (bounding boxes pop), user confirms.
export const SceneIdentify: React.FC = () => {
  const frame = useCurrentFrame();
  const confirmT = interpolate(frame, [120, 140], [0, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });
  const allConfirmed = frame > 130;

  return (
    <AbsoluteFill style={{ background: colors.bg, justifyContent: "center", alignItems: "center" }}>
      <AbsoluteFill style={{ background: `radial-gradient(circle at 50% 40%, #101418, ${colors.bgDeep})` }} />
      <div style={{ marginTop: -70 }}>
        <PhoneFrame width={PHONE_W}>
          <StatusBar />
          <div style={{ position: "relative", width: SCREEN_W, height: SCREEN_H }}>
            <Plate width={SCREEN_W} height={SCREEN_H} dim={0.9} />
            {FOODS.map((f, i) => {
              const w = SCREEN_W * f.rx * 2.2;
              const h = SCREEN_H * f.ry * 2.2;
              const x = SCREEN_W * f.cx - w / 2;
              const y = SCREEN_H * f.cy - h / 2;
              return (
                <FoodLabel
                  key={f.key}
                  x={x}
                  y={y}
                  w={w}
                  h={h}
                  label={f.label}
                  color={f.color}
                  delay={20 + i * 18}
                  confirmed={allConfirmed}
                />
              );
            })}

            {/* confirm banner */}
            <div
              style={{
                position: "absolute",
                bottom: 40,
                left: 40,
                right: 40,
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
                gap: 14,
                background: allConfirmed ? `${colors.green}22` : colors.card,
                border: `1.5px solid ${allConfirmed ? colors.green : colors.border}`,
                borderRadius: 18,
                padding: "22px 0",
                fontFamily: font,
                fontSize: 32,
                fontWeight: 700,
                color: colors.text,
                transform: `scale(${0.96 + confirmT * 0.04})`,
              }}
            >
              {allConfirmed ? "✓ Confirmed" : "Tap to confirm foods"}
            </div>
          </div>
        </PhoneFrame>
      </div>
      <Caption text="AI names each food — you confirm." highlight={["AI", "confirm"]} delay={16} bottom={110} />
    </AbsoluteFill>
  );
};
