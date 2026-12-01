import React from 'react';
import {AbsoluteFill, Audio, Composition, Sequence, staticFile} from 'remotion';
import {Backdrop, FPS, H, W} from './lib';
import {FILM21} from './film21';
import {FILM22, TOTAL22} from './film22';
import {TOUR} from './tour';
import {CLIP_CARD, CLIPS, JOURNEY, JourneyScenes, ToolCard} from './journey';
import {tw, useT} from './lib';
import {Versionless} from './edition';
import {AGENT, Agent, BENCH, Bench, BENTO, Bento, DEVICE, Device, DUO, DuoScene, INTRO, Intro, OUTRO, Outro, SPEED, Speed, WHATSNEW, WhatsNew} from './scenes';

// Scene order and lengths in seconds. Each scene fades itself in and out.
const SCENES: [string, number, React.FC][] = [
  ['Intro', INTRO, Intro],
  ['WhatsNew', WHATSNEW, WhatsNew],
  ['Speed', SPEED, Speed],
  ['Agent', AGENT, Agent],
  ['Benchmark', BENCH, Bench],
  ['Duo', DUO, DuoScene],
  ['Device', DEVICE, Device],
  ['Everything else', BENTO, Bento],
  ['Outro', OUTRO, Outro],
];
export const TOTAL = SCENES.reduce((a, s) => a + s[1], 0);
const f = (s: number) => Math.round(s * FPS);

const Promo: React.FC<{music: boolean}> = ({music}) => {
  let at = 0;
  return (
    <AbsoluteFill>
      <Backdrop />
      {SCENES.map(([name, dur, Comp]) => {
        const from = at;
        at += dur;
        return (
          <Sequence key={name} name={name} from={f(from)} durationInFrames={f(dur)}>
            <Comp />
          </Sequence>
        );
      })}
      {music && <Audio src={staticFile('music.wav')} />}
    </AbsoluteFill>
  );
};

// The AXe 2.1 film: same frame, same backdrop, its own scenes and music.
export const TOTAL21 = FILM21.reduce((a, s) => a + s[1], 0);
const Film21: React.FC<{music: boolean}> = ({music}) => {
  let at = 0;
  return (
    <AbsoluteFill>
      <Backdrop />
      {FILM21.map(([name, dur, Comp]) => {
        const from = at;
        at += dur;
        return (
          <Sequence key={name} name={name} from={f(from)} durationInFrames={f(dur)}>
            <Comp />
          </Sequence>
        );
      })}
      {music && <Audio src={staticFile('v21/music.wav')} />}
    </AbsoluteFill>
  );
};

// The earlier tour, feature by feature: AXe as it was at 2.1, with no version numbers in it.
export const TOTAL_TOUR = TOUR.reduce((a, s) => a + s[1], 0);
const Tour: React.FC<{music: boolean}> = ({music}) => {
  let at = 0;
  return (
    <Versionless.Provider value={true}>
      <AbsoluteFill>
        <Backdrop />
        {TOUR.map(([name, dur, Comp]) => {
          const from = at;
          at += dur;
          return (
            <Sequence key={name} name={name} from={f(from)} durationInFrames={f(dur)}>
              <Comp />
            </Sequence>
          );
        })}
        {music && <Audio src={staticFile('tour/music.wav')} />}
      </AbsoluteFill>
    </Versionless.Provider>
  );
};

const ClipCard: React.FC<{tool: number}> = ({tool}) => <ToolCard i={tool} u={useT()} dur={CLIP_CARD} dots={false} />;
/** A part's own fade in, and the film's fade out over its last part. */
const Part: React.FC<{len: number; last: boolean; children: React.ReactNode}> = ({len, last, children}) => {
  const t = useT();
  return <AbsoluteFill style={{opacity: Math.min(tw(t, 0, 0.25), last ? tw(t, len - 0.4, len, 1, 0) : 1)}}>{children}</AbsoluteFill>;
};
const Clip: React.FC<{id: string; music: boolean}> = ({id, music}) => {
  const clip = CLIPS.find((c) => c.id === id)!;
  let at = CLIP_CARD;
  return (
    <AbsoluteFill>
      <Backdrop />
      <Sequence durationInFrames={f(CLIP_CARD)}>
        <ClipCard tool={clip.tool} />
      </Sequence>
      {clip.parts.map(([a, b], i) => {
        const from = at;
        at += b - a;
        return (
          <Sequence key={a} from={f(from)} durationInFrames={f(b - a)}>
            <Part len={b - a} last={i === clip.parts.length - 1}>
              <Sequence from={-f(a)}>
                <JourneyScenes />
              </Sequence>
            </Part>
          </Sequence>
        );
      })}
      {music && <Audio src={staticFile(`tour2/${id}.wav`)} />}
    </AbsoluteFill>
  );
};

// The tour as one working session: the desk, out with the Duo, a build on the phone.
export const TOTAL_JOURNEY = JOURNEY.reduce((a, s) => a + s[1], 0);
const Journey: React.FC<{music: boolean}> = ({music}) => {
  let at = 0;
  return (
    <AbsoluteFill>
      <Backdrop />
      {JOURNEY.map(([name, dur, Comp]) => {
        const from = at;
        at += dur;
        return (
          <Sequence key={name} name={name} from={f(from)} durationInFrames={f(dur)}>
            <Comp />
          </Sequence>
        );
      })}
      {music && <Audio src={staticFile('tour2/music.wav')} />}
    </AbsoluteFill>
  );
};

// The AXe 2.2 film, for social media: what is new in the release.
const Film22: React.FC<{music: boolean}> = ({music}) => {
  let at = 0;
  return (
    <AbsoluteFill>
      <Backdrop />
      {FILM22.map(([name, dur, Comp]) => {
        const from = at;
        at += dur;
        return (
          <Sequence key={name} name={name} from={f(from)} durationInFrames={f(dur)}>
            <Comp />
          </Sequence>
        );
      })}
      {music && <Audio src={staticFile('v22/music.wav')} />}
    </AbsoluteFill>
  );
};

export const Root: React.FC = () => (
  <>
    <Composition id="Promo" component={Promo} durationInFrames={f(TOTAL)} fps={FPS} width={W} height={H} defaultProps={{music: true}} />
    <Composition id="Tour" component={Journey} durationInFrames={f(TOTAL_JOURNEY)} fps={FPS} width={W} height={H} defaultProps={{music: true}} />
    {/* The short films are as long as the tour on paper, because footage cannot be sought past a composition's end. Render frames 0 to clipLength only. */}
    {CLIPS.map((c) => (
      <Composition key={c.id} id={c.id} component={Clip} durationInFrames={f(TOTAL_JOURNEY)} fps={FPS} width={W} height={H} defaultProps={{id: c.id, music: true}} />
    ))}
    {/* As long as the tour on paper, like the short films: it shows the tour's footage. Render frames 0 to TOTAL22 only. */}
    <Composition id="Film22" component={Film22} durationInFrames={Math.max(f(TOTAL22), f(TOTAL_JOURNEY))} fps={FPS} width={W} height={H} defaultProps={{music: true}} />
    <Composition id="TourFeatures" component={Tour} durationInFrames={f(TOTAL_TOUR)} fps={FPS} width={W} height={H} defaultProps={{music: true}} />
    <Composition id="Film21" component={Film21} durationInFrames={f(TOTAL21)} fps={FPS} width={W} height={H} defaultProps={{music: true}} />
  </>
);
