import { Composition } from "remotion";
import { DemoVideo } from "./DemoVideo";
import { FPS, WIDTH, HEIGHT, TOTAL_SECONDS, sec } from "./theme";

export const RemotionRoot: React.FC = () => {
  return (
    <>
      <Composition
        id="DemoVideo"
        component={DemoVideo}
        durationInFrames={sec(TOTAL_SECONDS)}
        fps={FPS}
        width={WIDTH}
        height={HEIGHT}
      />
    </>
  );
};
