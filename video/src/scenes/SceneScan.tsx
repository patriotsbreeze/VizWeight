import React from "react";
import { AbsoluteFill, interpolate, useCurrentFrame, useVideoConfig } from "remotion";
import { colors, font } from "../theme";
import { PhoneFrame, StatusBar } from "../components/PhoneFrame";
import { Plate } from "../components/Plate";
import { PointCloud, ScanLine } from "../components/PointCloud";
import { Caption } from "../components/Caption";

const PHONE_W = 680;
const SCREEN_W = PHONE_W - 28;
const SCREEN_H = Math.round(PHONE_W * 2.16) - 28;

// Scan: phone over the plate; LiDAR point cloud accumulates.
export const SceneScan: React.FC = () => {
  const frame = useCurrentFrame();
  const { durationInFrames } = useVideoConfig();

  const enter = interpolate(frame, [0, 18], [80, 0], { extrapolateRight: "clamp" });
  const progress = interpolate(frame, [10, durationInFrames - 20], [0, 1], {
    extrapolateLeft: "clamp",
    extrapolateRight: "clamp",
  });
  const coverage = Math.round(progress * 100);
  const locked = frame > 24;

  return (
    <AbsoluteFill style={{ background: colors.bg, justifyContent: "center", alignItems: "center" }}>
      <AbsoluteFill style={{ background: `radial-gradient(circle at 50% 40%, #101418, ${colors.bgDeep})` }} />
      <div style={{ transform: `translateY(${enter}px)`, marginTop: -70 }}>
        <PhoneFrame width={PHONE_W}>
          <StatusBar />
          {/* live camera-ish area */}
          <div style={{ position: "relative", width: SCREEN_W, height: SCREEN_H }}>
            <Plate width={SCREEN_W} height={SCREEN_H} dim={0.85} />
            <PointCloud width={SCREEN_W} height={SCREEN_H} progress={progress} count={1100} />
            <ScanLine width={SCREEN_W} height={SCREEN_H} progress={progress} />

            {/* top pills */}
            <div style={{ position: "absolute", top: 90, left: 0, right: 0, display: "flex", justifyContent: "center", gap: 14 }}>
              <Pill on={locked} label={locked ? "Table: Locked" : "Finding table…"} />
              <Pill on color={colors.green} label={`Coverage ${coverage}%`} />
            </div>

            {/* coverage bar */}
            <div style={{ position: "absolute", bottom: 150, left: 60, right: 60 }}>
              <div style={{ height: 14, borderRadius: 8, background: colors.card, border: `1px solid ${colors.border}`, overflow: "hidden" }}>
                <div style={{ height: "100%", width: `${coverage}%`, background: colors.green, boxShadow: `0 0 16px ${colors.green}` }} />
              </div>
            </div>

            {/* capture button */}
            <div style={{ position: "absolute", bottom: 40, left: 0, right: 0, display: "flex", justifyContent: "center" }}>
              <div
                style={{
                  width: 96,
                  height: 96,
                  borderRadius: 50,
                  border: `5px solid ${progress > 0.95 ? colors.green : colors.textFaint}`,
                  boxShadow: progress > 0.95 ? `0 0 26px ${colors.green}` : "none",
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "center",
                }}
              >
                <div style={{ width: 72, height: 72, borderRadius: 40, background: progress > 0.95 ? colors.green : colors.textFaint }} />
              </div>
            </div>
          </div>
        </PhoneFrame>
      </div>
      <Caption text="3D-scan your meal with LiDAR." highlight={["3D-scan", "LiDAR"]} delay={14} bottom={110} />
    </AbsoluteFill>
  );
};

const Pill: React.FC<{ on: boolean; label: string; color?: string }> = ({ on, label, color = colors.textDim }) => (
  <div
    style={{
      display: "flex",
      alignItems: "center",
      gap: 8,
      background: "#0C0C12CC",
      border: `1px solid ${on ? color : colors.border}`,
      borderRadius: 100,
      padding: "8px 18px",
      fontFamily: font,
      fontSize: 24,
      fontWeight: 600,
      color: on ? colors.text : colors.textDim,
    }}
  >
    <span style={{ width: 10, height: 10, borderRadius: 6, background: on ? color : colors.textFaint }} />
    {label}
  </div>
);
