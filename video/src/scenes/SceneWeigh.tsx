import React from "react";
import { AbsoluteFill, interpolate, useCurrentFrame } from "remotion";
import { colors, font, fontMono } from "../theme";
import { PhoneFrame, StatusBar } from "../components/PhoneFrame";
import { CountUp } from "../components/MacroRing";
import { Caption } from "../components/Caption";

const PHONE_W = 680;
const SCREEN_W = PHONE_W - 28;
const SCREEN_H = Math.round(PHONE_W * 2.16) - 28;

// Weigh: enter one scale weight; physics resolves per-food mass.
export const SceneWeigh: React.FC = () => {
  const frame = useCurrentFrame();
  const weightP = interpolate(frame, [15, 70], [0, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });
  const eqGlow = interpolate(frame, [80, 100], [0, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });

  return (
    <AbsoluteFill style={{ background: colors.bg, justifyContent: "center", alignItems: "center" }}>
      <AbsoluteFill style={{ background: `radial-gradient(circle at 50% 40%, #101418, ${colors.bgDeep})` }} />
      <div style={{ marginTop: -70 }}>
        <PhoneFrame width={PHONE_W}>
          <StatusBar />
          <div style={{ position: "relative", width: SCREEN_W, height: SCREEN_H, padding: "60px 44px", boxSizing: "border-box" }}>
            <div style={{ fontFamily: font, fontSize: 34, fontWeight: 700, color: colors.text }}>Scale weight</div>
            <div style={{ fontFamily: font, fontSize: 24, color: colors.textDim, marginTop: 6 }}>
              Tare the plate, weigh the food, enter grams.
            </div>

            {/* scale */}
            <div style={{ marginTop: 60, display: "flex", flexDirection: "column", alignItems: "center" }}>
              <div
                style={{
                  width: 360,
                  height: 150,
                  borderRadius: 24,
                  background: colors.card,
                  border: `1.5px solid ${colors.border}`,
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "center",
                  boxShadow: `inset 0 0 40px #000`,
                }}
              >
                <span style={{ fontFamily: fontMono, fontSize: 96, fontWeight: 800, color: colors.green, textShadow: `0 0 24px ${colors.green}66` }}>
                  <CountUp to={430} progress={weightP} />
                </span>
                <span style={{ fontFamily: font, fontSize: 40, color: colors.textDim, marginLeft: 10, alignSelf: "flex-end", marginBottom: 24 }}>g</span>
              </div>
              <div style={{ width: 300, height: 22, background: "#0A0A10", borderRadius: 6, marginTop: -2, border: `1px solid ${colors.border}` }} />
            </div>

            {/* physics */}
            <div
              style={{
                marginTop: 70,
                padding: "28px 24px",
                borderRadius: 20,
                background: `${colors.green}0F`,
                border: `1.5px solid ${colors.green}${eqGlow > 0.5 ? "AA" : "44"}`,
                textAlign: "center",
                fontFamily: fontMono,
                fontSize: 33,
                color: colors.text,
                boxShadow: eqGlow > 0.5 ? `0 0 40px ${colors.green}33` : "none",
              }}
            >
              <div style={{ opacity: eqGlow }}>
                Volume <span style={{ color: colors.textDim }}>×</span> Density <span style={{ color: colors.green }}>→</span> Mass
              </div>
              <div style={{ fontFamily: font, fontSize: 22, color: colors.textDim, marginTop: 14, opacity: eqGlow }}>
                Bayesian split across every food
              </div>
            </div>

            {/* per-food mini split */}
            <div style={{ marginTop: 40, display: "flex", justifyContent: "space-between", opacity: eqGlow }}>
              {[
                { l: "Mango", g: 250, c: colors.amber },
                { l: "Rice", g: 110, c: "#EFEFE6" },
                { l: "Chicken", g: 70, c: "#C98A5A" },
              ].map((x) => (
                <div key={x.l} style={{ textAlign: "center", fontFamily: font }}>
                  <div style={{ fontFamily: fontMono, fontSize: 40, fontWeight: 800, color: x.c }}>
                    <CountUp to={x.g} progress={eqGlow} />g
                  </div>
                  <div style={{ fontSize: 22, color: colors.textDim }}>{x.l}</div>
                </div>
              ))}
            </div>
          </div>
        </PhoneFrame>
      </div>
      <Caption text="Add one scale weight. Physics does the rest." highlight={["Physics"]} delay={14} bottom={110} />
    </AbsoluteFill>
  );
};
