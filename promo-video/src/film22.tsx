import React from 'react';
import {AbsoluteFill, Easing, Img, Sequence, staticFile} from 'remotion';
import {C, FONT, GRAD, MONO, outExpo, tw, useT, VideoAt} from './lib';
import {Phone} from './hardware';
import {Beat, BeatT, CLIPS, cut, JourneyScenes, Phase, ToolCard, Words} from './journey';

// The AXe 2.2 film, for social media: what is new in this release. Most of it is Builds, shown with
// the tour's own footage. The simulator features after it were recorded in the AXe Mirror app
// running in an iPhone simulator (public/v22). One message a slide; every length is a whole number
// of half seconds, for the music.

const fill: React.CSSProperties = {width: '100%', height: '100%', objectFit: 'cover', display: 'block'};
const fade = (t: number, dur: number, inFor = 0.4, outFor = 0.4) =>
  Math.min(tw(t, 0, inFor, 0, 1, Easing.out(Easing.quad)), tw(t, dur - outFor, dur, 1, 0, Easing.in(Easing.quad)));

// ───────────────────────────── 1. Title ─────────────────────────────
export const TITLE22 = 3.5;
const Lockup22: React.FC<{h: number; o: number; two: number}> = ({h, o, two}) => {
  const fs = (h * (276 / 315)) / 0.715;
  return (
    <div style={{display: 'flex', alignItems: 'flex-end', gap: h * 0.16}}>
      <Img src={staticFile('axe-text.png')} style={{height: h, display: 'block', opacity: o}} />
      <div
        style={{
          fontFamily: FONT,
          fontWeight: 600,
          fontSize: fs,
          lineHeight: 1,
          letterSpacing: '-0.05em',
          marginBottom: h * (24 / 315) - fs * 0.1575 + fs * 0.008,
          backgroundImage: GRAD,
          WebkitBackgroundClip: 'text',
          backgroundClip: 'text',
          color: 'transparent',
          paddingRight: fs * 0.05,
          opacity: two,
          transform: `translateY(${(1 - two) * 40}px)`,
        }}
      >
        2.2
      </div>
    </div>
  );
};
export const Title22: React.FC = () => {
  const t = useT();
  const icon = tw(t, 0.1, 1.2);
  const glow = 0.5 + 0.5 * Math.sin(t * 2.2);
  return (
    <AbsoluteFill style={{opacity: fade(t, TITLE22, 0.4, 0.3), alignItems: 'center', justifyContent: 'center', transform: `scale(${tw(t, TITLE22 - 0.3, TITLE22, 1, 1.04, Easing.in(Easing.quad))})`}}>
      <div style={{display: 'flex', alignItems: 'center', gap: 56, transform: `translateY(-50px) scale(${tw(t, 0, TITLE22, 0.97, 1.03, (x) => x)})`}}>
        <Img
          src={staticFile('icon.png')}
          style={{width: 280, height: 280, opacity: icon, transform: `scale(${0.7 + icon * 0.3}) rotate(${(1 - icon) * -8}deg)`, filter: `blur(${(1 - icon) * 16}px) drop-shadow(0 0 ${30 + glow * 30}px rgba(34,211,238,${0.35 + glow * 0.2}))`}}
        />
        <Lockup22 h={176} o={tw(t, 0.4, 1.2)} two={tw(t, 0.8, 1.6)} />
      </div>
      <div style={{position: 'absolute', top: 740, width: '100%', display: 'flex', justifyContent: 'center'}}>
        <Words t={t} at={1.5} text="Here’s what’s new." style={{fontFamily: FONT, fontWeight: 500, fontSize: 58, letterSpacing: '-0.025em', color: C.text, justifyContent: 'center'}} />
      </div>
    </AbsoluteFill>
  );
};

// ───────────────────────────── 2. Builds ─────────────────────────────
export const BUILDS_CARD = 2.5;
export const BuildsCard: React.FC = () => <ToolCard i={2} u={useT()} dur={BUILDS_CARD} dots={false} label="New · Builds" />;

// The tour's own telling of it: the request, the build, the install and the app.
const [BUILDS_FROM, BUILDS_TO] = CLIPS[2].parts[0];
export const BUILDS_STORY = BUILDS_TO - BUILDS_FROM;
export const BuildsStory: React.FC = () => {
  const t = useT();
  return (
    <AbsoluteFill style={{opacity: fade(t, BUILDS_STORY, 0.25, 0.4)}}>
      <Sequence from={-Math.round(BUILDS_FROM * 60)}>
        <JourneyScenes />
      </Sequence>
    </AbsoluteFill>
  );
};

/** A card of large words and nothing else. */
const BigCard: React.FC<{dur: number; label?: string; text: string; grad?: string[]}> = ({dur, label, text, grad}) => {
  const t = useT();
  const p = tw(t, 0, 0.22);
  return (
    <AbsoluteFill style={{opacity: Math.min(p, tw(t, dur - 0.12, dur, 1, 0, Easing.in(Easing.quad))), alignItems: 'center', justifyContent: 'center', transform: `scale(${1.06 - 0.06 * p + 0.02 * (t / dur)})`}}>
      {label && <div style={{fontFamily: MONO, fontSize: 30, letterSpacing: '0.26em', textTransform: 'uppercase', color: C.cyan, marginBottom: 34}}>{label}</div>}
      <Words t={t} at={0.05} text={text} grad={grad} style={{fontFamily: FONT, fontWeight: 600, fontSize: 104, lineHeight: 1.04, letterSpacing: '-0.04em', color: C.text, justifyContent: 'center', maxWidth: 1600}} />
    </AbsoluteFill>
  );
};
export const NO_CABLE = 2.5;
export const NoCable: React.FC = () => <BigCard dur={NO_CABLE} text="No TestFlight. No cable." grad={['No']} />;

// ───────────────────────────── 3. Your simulators, from your phone ─────────────────────────────
// AXe Mirror in an iPhone 18 Pro Max simulator, connected to a host on the same Mac. Times are
// seconds in each recording.
const PHONE_H = 930;
const PhoneFilm: React.FC<{src: string; time: number; from?: number; mix?: number}> = ({src, time, from, mix = 1}) => (
  <div style={{position: 'absolute', left: 1320 - (PHONE_H * 0.4603 * 0.962 + PHONE_H * 0.038) / 2, top: (1080 - PHONE_H) / 2}}>
    <Phone height={PHONE_H} aspect={1320 / 2868} island={false}>
      <VideoAt src={src} time={time} style={{...fill, position: 'absolute', inset: 0}} />
      {from !== undefined && mix < 1 && (
        <div style={{position: 'absolute', inset: 0, opacity: 1 - mix}}>
          <VideoAt src={src} time={from} style={fill} />
        </div>
      )}
    </Phone>
  </div>
);
/** A scene of one recording: the phone on the right, one message at a time on the left. */
const PhoneScene: React.FC<{src: string; phases: Phase[]; dur: number; beats: (at: Record<string, number>, end: Record<string, number>) => BeatT[]}> = ({src, phases, dur, beats}) => {
  const t = useT();
  const c = cut(phases);
  const {src: time, from, mix} = c.srcAt(t);
  return (
    <AbsoluteFill style={{opacity: fade(t, dur, 0.3, 0.3)}}>
      <div style={{position: 'absolute', inset: 0, transform: `translateY(${tw(t, 0, 0.8, 30, 0)}px)`}}>
        <PhoneFilm src={src} time={time} from={from} mix={mix} />
      </div>
      {beats(c.at, c.end).map((b) => (
        <Beat key={b.from} t={t} b={b} top={380} width={760} />
      ))}
    </AbsoluteFill>
  );
};

export const SIMS = 12.5;
export const Sims: React.FC = () => (
  <PhoneScene
    src="v22/simulators.mp4"
    dur={SIMS}
    phases={[
      // The Mac in the app, its menu, and its simulators.
      {name: 'list', segs: [{a: 0.8, b: 7.4, rate: 1}]},
      // "Opening iPhone 18 Pro", the picture, and two swipes in it.
      {name: 'open', segs: [{a: 7.4, b: 9.4, rate: 1}, {a: 9.4, b: 17.4, rate: 2.1}]},
    ]}
    beats={(at) => [
      {from: 0.2, to: at.open - 0.1, label: 'New · Mirror', title: 'Pick a simulator from your phone.', grad: ['from', 'your', 'phone.']},
      {from: at.open + 0.25, to: SIMS, label: 'New · Mirror', title: 'Open it. It’s live.', grad: ['live.']},
    ]}
  />
);

export const NEW_SIM = 4.5;
export const NewSim: React.FC = () => (
  <PhoneScene
    src="v22/new.mp4"
    dur={NEW_SIM}
    phases={[{name: 'new', segs: [{a: 0.9, b: 5.9, rate: 1.15}]}]}
    beats={() => [{from: 0.15, to: NEW_SIM, label: 'New · Mirror', title: 'Or create a new one.', grad: ['new', 'one.']}]}
  />
);

// ───────────────────────────── 4. iPhone Duo ─────────────────────────────
// AXe Mirror on an iPad on its side (iPad Pro 13-inch simulator), folding an iPhone Duo simulator
// that has Trips open. Trips changes its layout with the fold.
const TAB_W = 1060;
const TAB_ASPECT = 2752 / 2064;
/** An iPad on its side, drawn: a band, a bezel and the screen. */
const Tablet: React.FC<{children: React.ReactNode}> = ({children}) => {
  const h = TAB_W / TAB_ASPECT;
  const bezel = 20;
  return (
    <div style={{position: 'absolute', left: 1920 - 70 - TAB_W - 2 * bezel, top: (1080 - h - 2 * bezel) / 2, width: TAB_W + 2 * bezel, height: h + 2 * bezel, borderRadius: 44, background: 'linear-gradient(135deg, #5d6470 0%, #2b3038 22%, #14171c 50%, #30353d 78%, #6a717d 100%)', boxShadow: '0 50px 130px rgba(0,0,0,0.6), 0 0 80px rgba(34,211,238,0.07)'}}>
      <div style={{position: 'absolute', inset: 4, borderRadius: 40, background: '#000'}} />
      <div style={{position: 'absolute', left: bezel, top: bezel, width: TAB_W, height: h, borderRadius: 24, overflow: 'hidden', background: '#000'}}>{children}</div>
    </div>
  );
};
export const DUO22 = 16.0;
const DUO_CUT = cut([
  // The Duo closed, on its front screen: Trips in its narrow layout. Then Fold, and the 3D Duo.
  {name: 'front', segs: [{a: 4.2, b: 9.6, rate: 1.4}]},
  // Open: the 3D Duo opens, and the picture comes back flat, with Trips across the whole screen.
  {name: 'open', segs: [{a: 9.6, b: 14.0, rate: 1.5}, {a: 14.0, b: 17.6, rate: 1.4}]},
  // Half open, like a book. 17.6 to 24.4 is the open Duo standing still.
  {name: 'half', segs: [{a: 24.4, b: 28.4, rate: 1}, {a: 28.4, b: 32.4, rate: 1.4}]},
]);
export const Duo22: React.FC = () => {
  const t = useT();
  const {src: time} = DUO_CUT.srcAt(t);
  const at = DUO_CUT.at;
  const label = 'New · iPhone Duo';
  const beats: BeatT[] = [
    {from: 0.15, to: at.open - 0.1, label, title: 'Fold a Duo simulator from the app.', grad: ['Fold']},
    {from: at.open + 0.25, to: at.half - 0.1, label, title: 'Open it. Your app fills the screen.', grad: ['Open']},
    {from: at.half + 0.25, to: DUO22, label, title: 'Fold it. Your app follows.', grad: ['follows.']},
  ];
  return (
    <AbsoluteFill style={{opacity: fade(t, DUO22, 0.3, 0.3)}}>
      <div style={{position: 'absolute', inset: 0, transform: `translateY(${tw(t, 0, 0.8, 30, 0)}px)`}}>
        <Tablet>
          <VideoAt src="v22/duo-ipad.mp4" time={time} style={{...fill, position: 'absolute', inset: 0}} />
        </Tablet>
      </div>
      {beats.map((b) => (
        <Beat key={b.from} t={t} b={b} top={380} width={600} />
      ))}
    </AbsoluteFill>
  );
};

// ───────────────────────────── 5. Faster typing ─────────────────────────────
// CHANGELOG v2.2.0: `type`, 30 characters, 1.05 s in v2.1.0 and 0.13 s now. Each field fills in real
// time, and the race is run twice, because the new one is over in a blink.
export const SPEED22 = 7.0;
const TYPED = 'The quick brown fox jumps over'; // 30 characters
const RUNS = [1.6, 4.3];
export const Speed22: React.FC = () => {
  const t = useT();
  const go = t >= RUNS[1] ? RUNS[1] : RUNS[0];
  // Both fields empty for a moment before the second run.
  const clear = t > RUNS[1] - 0.5 && t < RUNS[1];
  const row = (y: number, name: string, secs: number, now: boolean) => {
    const dt = clear ? 0 : Math.max(0, t - go);
    const n = Math.min(TYPED.length, Math.floor((dt / secs) * TYPED.length));
    const done = dt >= secs;
    return (
      <div style={{position: 'absolute', left: 800, top: y, width: 1010}}>
        <div style={{display: 'flex', alignItems: 'baseline', justifyContent: 'space-between', marginBottom: 14}}>
          <div style={{fontFamily: MONO, fontSize: 24, letterSpacing: '0.16em', textTransform: 'uppercase', color: now ? C.cyan : C.sub}}>{name}</div>
          <div style={{fontFamily: FONT, fontWeight: 600, fontSize: 54, letterSpacing: '-0.03em', color: now ? C.text : C.sub, opacity: done ? 1 : 0.35}}>{Math.min(dt, secs).toFixed(2)} s</div>
        </div>
        <div
          style={{
            height: 92,
            borderRadius: 22,
            padding: '0 30px',
            display: 'flex',
            alignItems: 'center',
            background: 'linear-gradient(180deg, rgba(17,22,32,0.92), rgba(9,12,18,0.94))',
            border: `1px solid ${now && done ? 'rgba(34,211,238,0.55)' : C.line}`,
            boxShadow: now && done ? '0 0 50px rgba(34,211,238,0.18)' : 'none',
            fontFamily: MONO,
            fontSize: 38,
            color: C.text,
            whiteSpace: 'pre',
          }}
        >
          {TYPED.slice(0, n)}
          <span style={{width: 3, height: 44, marginLeft: 3, background: C.cyan, opacity: done ? (Math.floor(t * 2.5) % 2 === 0 ? 0.9 : 0) : 0.9}} />
        </div>
      </div>
    );
  };
  return (
    <AbsoluteFill style={{opacity: fade(t, SPEED22, 0.3, 0.3)}}>
      <Beat t={t} b={{from: 0.1, to: SPEED22, label: 'Also new', title: 'Typing is 8× faster.', grad: ['8×']}} top={380} width={600} />
      {row(300, 'AXe 2.1', 1.05, false)}
      {row(540, 'AXe 2.2', 0.13, true)}
      <div style={{position: 'absolute', left: 800, top: 790, fontFamily: FONT, fontSize: 24, color: C.muted, opacity: tw(t, 0.6, 1.1)}}>Typing 30 characters into a simulator, in real time.</div>
    </AbsoluteFill>
  );
};

// ───────────────────────────── 6. And more ─────────────────────────────
// A board of the smaller changes, in tiles of different sizes on a grid of 12 by 6.
export const MORE = 10.0;
type Tile = {c: string; r: string; big?: string; mono?: string; text: string; tone?: 'hero' | 'cyan' | 'purple'; size?: number; was?: [string, number]};
const TILES: Tile[] = [
  {c: '1 / 5', r: '1 / 4', big: '0.08 s', text: 'A tap.', tone: 'hero', size: 150, was: ['It was 0.24 s', 0.08 / 0.24]},
  {c: '5 / 9', r: '1 / 3', mono: 'axe remote', text: 'One command for your Mac.', tone: 'cyan'},
  {c: '9 / 13', r: '1 / 3', big: 'Together', text: 'Every paired device, connected at once.'},
  {c: '5 / 8', r: '3 / 5', big: '0.11 s', text: 'A key press.', size: 92, was: ['It was 0.28 s', 0.11 / 0.28]},
  {c: '8 / 13', r: '3 / 4', mono: '--semantic-press', text: 'Press a control as VoiceOver does.'},
  {c: '8 / 11', r: '4 / 5', big: 'Rotate', text: 'Landscape, upright and wide.', size: 50},
  {c: '11 / 13', r: '4 / 5', big: 'Info', text: 'What is on screen.', size: 50},
  {c: '1 / 5', r: '4 / 6', big: 'Xcode 26', text: 'Works with it alone.', tone: 'purple', size: 84},
  {c: '1 / 5', r: '6 / 7', big: 'Events', text: 'For scripts that watch the host.', size: 44},
  {c: '5 / 8', r: '5 / 7', big: 'Restart', text: 'A simulator that stops answering.', size: 70},
  {c: '8 / 10', r: '5 / 7', big: '20 ms', text: 'Swipes move like a real finger.', size: 66},
  {c: '10 / 13', r: '5 / 7', big: '0.1%', text: 'Of a core, for an idle host.', tone: 'cyan', size: 92},
];
export const More: React.FC = () => {
  const t = useT();
  return (
    <AbsoluteFill style={{opacity: fade(t, MORE, 0.3, 0.4)}}>
      <div style={{position: 'absolute', left: 70, right: 70, top: 48, display: 'flex', alignItems: 'baseline', justifyContent: 'space-between', opacity: tw(t, 0, 0.5)}}>
        <div style={{fontFamily: FONT, fontWeight: 600, fontSize: 52, letterSpacing: '-0.03em', color: C.text}}>
          And more in <span style={{backgroundImage: GRAD, WebkitBackgroundClip: 'text', backgroundClip: 'text', color: 'transparent'}}>AXe 2.2</span>
        </div>
        <div style={{fontFamily: MONO, fontSize: 20, color: C.muted, letterSpacing: '0.16em'}}>FULL CHANGELOG · AXE-CLI.COM</div>
      </div>
      <div style={{position: 'absolute', left: 70, right: 70, top: 140, bottom: 50, display: 'grid', gridTemplateColumns: 'repeat(12, 1fr)', gridTemplateRows: 'repeat(6, 1fr)', gap: 16}}>
        {TILES.map((tile, i) => {
          // Tiles arrive in a sweep from the top left, a beat apart, and each lifts a little as it lands.
          const col = parseInt(tile.c, 10), row = parseInt(tile.r, 10);
          const at = 0.35 + (col + row * 2.2) * 0.075;
          const p = tw(t, at, at + 0.8);
          const short = tile.r === '3 / 4' || tile.r === '4 / 5' || tile.r === '6 / 7';
          const bg =
            tile.tone === 'hero'
              ? 'linear-gradient(150deg, rgba(34,211,238,0.20), rgba(59,130,246,0.12) 45%, rgba(124,58,237,0.18))'
              : tile.tone === 'cyan'
                ? 'linear-gradient(160deg, rgba(34,211,238,0.12), rgba(12,16,23,0.82) 70%)'
                : tile.tone === 'purple'
                  ? 'linear-gradient(160deg, rgba(124,58,237,0.20), rgba(12,16,23,0.82) 75%)'
                  : 'linear-gradient(160deg, rgba(23,29,42,0.92), rgba(12,16,23,0.82))';
          return (
            <div
              key={i}
              style={{
                gridColumn: tile.c,
                gridRow: tile.r,
                borderRadius: 26,
                padding: short ? '14px 26px' : '24px 30px',
                background: bg,
                border: `1px solid ${tile.tone ? 'rgba(103,232,249,0.26)' : C.line}`,
                boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.06)',
                opacity: p,
                transform: `scale(${0.88 + p * 0.12}) translateY(${(1 - p) * 26}px)`,
                display: 'flex',
                flexDirection: short ? 'row' : 'column',
                alignItems: short ? 'baseline' : 'stretch',
                gap: short ? 18 : 0,
                justifyContent: short ? 'flex-start' : tile.was ? 'space-between' : 'center',
                overflow: 'hidden',
                minWidth: 0,
              }}
            >
              <div style={{display: short ? 'contents' : 'block'}}>
                {tile.big && (
                  <div style={{fontFamily: FONT, fontWeight: 600, fontSize: tile.size ?? 70, letterSpacing: '-0.04em', lineHeight: 1.05, whiteSpace: 'nowrap', backgroundImage: GRAD, WebkitBackgroundClip: 'text', backgroundClip: 'text', color: 'transparent', paddingBottom: 6}}>
                    {tile.big}
                  </div>
                )}
                {tile.mono && <div style={{fontFamily: MONO, fontSize: short ? 34 : 44, color: C.cyanLight, whiteSpace: 'nowrap', lineHeight: 1.4}}>{tile.mono}</div>}
                <div style={{fontFamily: FONT, fontSize: short ? 24 : 28, color: C.sub, marginTop: short ? 0 : 8, lineHeight: 1.25}}>{tile.text}</div>
              </div>
              {tile.was && (
                // Before and now, to scale.
                <div>
                  <div style={{height: 12, borderRadius: 6, background: 'rgba(148,163,184,0.35)', width: `${tw(t, at + 0.5, at + 1.3) * 100}%`}} />
                  <div style={{height: 12, borderRadius: 6, background: GRAD, width: `${tw(t, at + 0.7, at + 1.2) * tile.was[1] * 100}%`, marginTop: 8}} />
                  <div style={{fontFamily: FONT, fontSize: 22, color: C.muted, marginTop: 10}}>{tile.was[0]}</div>
                </div>
              )}
            </div>
          );
        })}
      </div>
    </AbsoluteFill>
  );
};

// ───────────────────────────── 7. End card ─────────────────────────────
export const END22 = 6.5;
export const End22: React.FC = () => {
  const t = useT();
  const glow = 0.5 + 0.5 * Math.sin(t * 2.2);
  const cmd = 'brew upgrade cameroncooke/axe/axe';
  const n = Math.round(tw(t, 1.3, 2.1, 0, cmd.length, (x) => x));
  return (
    <AbsoluteFill style={{opacity: Math.min(tw(t, 0, 0.5, 0, 1, Easing.out(Easing.quad)), tw(t, END22 - 0.8, END22 - 0.1, 1, 0, Easing.in(Easing.quad)))}}>
      <AbsoluteFill style={{alignItems: 'center', justifyContent: 'center'}}>
        <div style={{display: 'flex', alignItems: 'center', gap: 44, transform: 'translateY(-200px)'}}>
          <Img src={staticFile('icon.png')} style={{width: 180, height: 180, opacity: tw(t, 0.1, 0.9), transform: `scale(${tw(t, 0.1, 1.1, 0.8, 1, outExpo)})`, filter: `drop-shadow(0 0 ${26 + glow * 26}px rgba(34,211,238,0.45))`}} />
          <Lockup22 h={124} o={tw(t, 0.2, 1.0)} two={tw(t, 0.4, 1.2)} />
        </div>
        <div style={{position: 'absolute', top: 470, width: '100%', display: 'flex', justifyContent: 'center'}}>
          <Words t={t} at={0.6} text="Out now." style={{fontFamily: FONT, fontWeight: 600, fontSize: 76, color: C.text, letterSpacing: '-0.03em', justifyContent: 'center'}} />
        </div>
        <div style={{position: 'absolute', top: 620, width: '100%', display: 'flex', justifyContent: 'center', opacity: tw(t, 1.1, 1.6)}}>
          <div style={{fontFamily: MONO, fontSize: 34, color: C.text, padding: '22px 38px', borderRadius: 20, background: 'rgba(12,16,23,0.85)', border: '1px solid rgba(34,211,238,0.35)', boxShadow: '0 0 50px rgba(34,211,238,0.12)', whiteSpace: 'pre'}}>
            <span style={{color: C.cyan}}>❯ </span>
            {cmd.slice(0, n)}
            <span style={{opacity: 0}}>{cmd.slice(n)}</span>
          </div>
        </div>
        <div style={{position: 'absolute', top: 780, width: '100%', textAlign: 'center', opacity: tw(t, 2.1, 2.6)}}>
          <div style={{fontFamily: FONT, fontSize: 32, color: C.text}}>AXe Mirror 1.2 for iPhone and iPad: free on the App Store</div>
          <div style={{fontFamily: FONT, fontSize: 30, color: C.sub, marginTop: 12, letterSpacing: '0.02em'}}>axe-cli.com</div>
        </div>
        <div style={{position: 'absolute', bottom: 40, width: '100%', textAlign: 'center', fontFamily: FONT, fontSize: 17, color: C.muted, opacity: tw(t, 2.6, 3.1)}}>
          Real sessions, shown faster than real time. Recorded on a Mac, an iPhone Duo and in the iPhone simulator. Device bodies illustrated.
        </div>
      </AbsoluteFill>
    </AbsoluteFill>
  );
};

export const FILM22: [string, number, React.FC][] = [
  ['Title', TITLE22, Title22],
  ['Builds', BUILDS_CARD, BuildsCard],
  ['Builds story', BUILDS_STORY, BuildsStory],
  ['No TestFlight', NO_CABLE, NoCable],
  ['Simulators', SIMS, Sims],
  ['New simulator', NEW_SIM, NewSim],
  ['iPhone Duo', DUO22, Duo22],
  ['Faster typing', SPEED22, Speed22],
  ['And more', MORE, More],
  ['End card', END22, End22],
];
export const TOTAL22 = FILM22.reduce((a, x) => a + x[1], 0);
