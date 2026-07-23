import React from "react";
import { colors } from "../theme";

// A centered iPhone-style bezel that wraps a mock app "screen".
export const PhoneFrame: React.FC<{
  children: React.ReactNode;
  width?: number;
  scale?: number;
}> = ({ children, width = 620, scale = 1 }) => {
  const height = width * 2.16; // ~19.5:9 aspect
  const radius = width * 0.13;

  return (
    <div
      style={{
        width,
        height,
        transform: `scale(${scale})`,
        borderRadius: radius,
        background: "#000",
        padding: 14,
        boxShadow:
          "0 40px 120px rgba(0,0,0,0.6), 0 0 0 2px #2A2A34, inset 0 0 0 1px #000",
        position: "relative",
      }}
    >
      {/* screen */}
      <div
        style={{
          width: "100%",
          height: "100%",
          borderRadius: radius - 14,
          overflow: "hidden",
          background: colors.bg,
          position: "relative",
        }}
      >
        {children}
      </div>
      {/* dynamic island */}
      <div
        style={{
          position: "absolute",
          top: 30,
          left: "50%",
          transform: "translateX(-50%)",
          width: width * 0.3,
          height: width * 0.075,
          background: "#000",
          borderRadius: 100,
          zIndex: 10,
        }}
      />
    </div>
  );
};

// Status bar row for inside a screen.
export const StatusBar: React.FC = () => (
  <div
    style={{
      display: "flex",
      justifyContent: "space-between",
      alignItems: "center",
      padding: "22px 40px 6px",
      color: colors.text,
      fontSize: 26,
      fontWeight: 600,
    }}
  >
    <span>9:41</span>
    <span style={{ letterSpacing: 2, color: colors.textDim, fontSize: 22 }}>
      ●●● ▮
    </span>
  </div>
);
