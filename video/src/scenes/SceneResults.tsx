import React from "react";
import { AbsoluteFill, interpolate, useCurrentFrame } from "remotion";
import { colors, font, fontMono } from "../theme";
import { PhoneFrame, StatusBar } from "../components/PhoneFrame";
import { MacroRing, CountUp } from "../components/MacroRing";
import { Caption } from "../components/Caption";

const PHONE_W = 680;
const SCREEN_W = PHONE_W - 28;
const SCREEN_H = Math.round(PHONE_W * 2.16) - 28;

const MACROS = [
  { l: "Protein", g: 27, frac: 0.34, c: colors.green },
  { l: "Carbs", g: 68, frac: 0.62, c: colors.carb },
  { l: "Fat", g: 5, frac: 0.14, c: colors.blue },
];

// Results: calorie ring + macro rings fill, numbers count up.
export const SceneResults: React.FC = () => {
  const frame = useCurrentFrame();
  const p = interpolate(frame, [10, 70], [0, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });

  return (
    <AbsoluteFill style={{ background: colors.bg, justifyContent: "center", alignItems: "center" }}>
      <AbsoluteFill style={{ background: `radial-gradient(circle at 50% 40%, #101418, ${colors.bgDeep})` }} />
      <div style={{ marginTop: -70 }}>
        <PhoneFrame width={PHONE_W}>
          <StatusBar />
          <div style={{ position: "relative", width: SCREEN_W, height: SCREEN_H, padding: "50px 44px", boxSizing: "border-box", display: "flex", flexDirection: "column", alignItems: "center" }}>
            <div style={{ fontFamily: font, fontSize: 34, fontWeight: 800, color: colors.text, alignSelf: "flex-start" }}>Your meal</div>

            {/* big calorie ring */}
            <div style={{ marginTop: 40 }}>
              <MacroRing
                size={360}
                stroke={34}
                color={colors.amber}
                fraction={0.72}
                progress={p}
                centerTop={String(Math.round(interpolate(Math.min(1, p), [0, 1], [0, 410])))}
                centerBottom="CALORIES"
              />
            </div>

            {/* macro rings */}
            <div style={{ marginTop: 56, display: "flex", justifyContent: "space-between", width: "100%" }}>
              {MACROS.map((m) => (
                <div key={m.l} style={{ display: "flex", flexDirection: "column", alignItems: "center", gap: 14 }}>
                  <MacroRing size={150} stroke={16} color={m.c} fraction={m.frac} progress={p} centerTop={""} centerBottom={""} />
                  <div style={{ marginTop: -110, fontFamily: fontMono, fontSize: 34, fontWeight: 800, color: colors.text }}>
                    <CountUp to={m.g} progress={p} suffix="g" />
                  </div>
                  <div style={{ marginTop: 66, fontFamily: font, fontSize: 26, color: colors.textDim }}>{m.l}</div>
                </div>
              ))}
            </div>

            {/* food list */}
            <div style={{ marginTop: 50, width: "100%", opacity: interpolate(frame, [50, 70], [0, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp" }) }}>
              {[
                { l: "Mango", g: 250, k: 150 },
                { l: "Rice", g: 110, k: 143 },
                { l: "Chicken", g: 70, k: 117 },
              ].map((f) => (
                <div key={f.l} style={{ display: "flex", justifyContent: "space-between", padding: "16px 0", borderBottom: `1px solid ${colors.border}`, fontFamily: font, fontSize: 28, color: colors.text }}>
                  <span>{f.l} <span style={{ color: colors.textDim }}>· {f.g}g</span></span>
                  <span style={{ fontFamily: fontMono, color: colors.amber }}>{f.k} kcal</span>
                </div>
              ))}
            </div>
          </div>
        </PhoneFrame>
      </div>
      <Caption text="Accurate calories and macros." highlight={["Accurate"]} delay={14} bottom={110} />
    </AbsoluteFill>
  );
};
