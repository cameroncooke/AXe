import React from 'react';
import {AbsoluteFill, Easing, Img, Sequence, staticFile} from 'remotion';
import {C, Fade, FONT, GRAD, inOut, MONO, outExpo, Rise, tw, useT, VideoAt} from './lib';
import {Duo, Phone} from './hardware';

// The tour: one working session, start to finish. An agent adds a feature at the desk and tests it in
// the simulator; its owner goes out, carries on from an iPhone Duo with the agent beside AXe Mirror,
// checks the work by hand, asks for a build and installs it on the Duo.
//
// One take, recorded twice at once: the Mac's screen (public/tour2/mac.mp4) and the iPhone Duo's own
// screen recording (public/tour2/duo.mp4). "M" times are seconds in the Mac's original recording and
// "D" times are seconds in the Duo's.
const DUO_SRC = 'tour2/duo.mp4';
const MAC_SRC = 'tour2/mac.mp4';
const SRC_RATE = 3; // see VideoAt: keeps the frozen frame number inside the composition
const MAC_T0 = 50; // mac.mp4 starts 50 s into the Mac's recording
/** The Mac shows at `D + MAC_LAG` what the Duo shows at `D`. Measured from six changes of the simulator's picture. */
const MAC_LAG = 44.0;

// ───────────────────────────── The cut ─────────────────────────────
export type Seg = {a: number; b: number; rate: number; dissolve?: boolean};
export type Phase = {name: string; segs: Seg[]};
const segDur = (s: Seg) => (s.b - s.a) / s.rate;
export const cut = (phases: Phase[]) => {
  const at: Record<string, number> = {};
  const end: Record<string, number> = {};
  let acc = 0;
  for (const p of phases) {
    at[p.name] = acc;
    for (const s of p.segs) acc += segDur(s);
    end[p.name] = acc;
  }
  /** The source time shown at story time `t`, and the frame to dissolve from just after a cut. */
  const srcAt = (t: number): {src: number; from?: number; mix: number} => {
    let o = 0;
    let last = phases[0].segs[0].a;
    for (const p of phases) {
      for (const s of p.segs) {
        const d = segDur(s);
        if (t < o + d) {
          const src = s.a + (t - o) * s.rate;
          if (s.dissolve && t - o < 0.35) return {src, from: last, mix: (t - o) / 0.35};
          return {src, mix: 1};
        }
        o += d;
        last = s.b;
      }
    }
    return {src: last, mix: 1};
  };
  /** The story time at which source time `src` is on screen (the next cut, if it was cut). */
  const storyOf = (src: number) => {
    let o = 0;
    for (const p of phases) {
      for (const s of p.segs) {
        if (src < s.a) return o;
        if (src <= s.b) return o + (src - s.a) / s.rate;
        o += segDur(s);
      }
    }
    return o;
  };
  return {at, end, total: acc, srcAt, storyOf};
};

// At the desk, in M. The prompt is pasted at 61.5 and sent at 65; the rebuilt app is back at 78 with
// its search field; "Japan" is typed at 85.5. The transcript starts to scroll at 93, after this ends.
const DESK_CUT = cut([
  {name: 'ask', segs: [{a: 58.6, b: 66.6, rate: 1.5}]},
  {name: 'code', segs: [{a: 66.6, b: 75.6, rate: 3}]},
  {name: 'test', segs: [{a: 75.6, b: 90.8, rate: 1.9}]},
]);

// Out, in D.
const OUT_CUT = cut([
  // Home screen, the agent's app, AXe Mirror beside it. 1.1 to 3.5 is a list of other sessions.
  {name: 'open', segs: [{a: 0, b: 1.05, rate: 1}, {a: 3.6, b: 11.0, rate: 1.35, dissolve: true}]},
  // Connect, the Mac's page, its simulators, "Waiting for the picture". Before 25.4 nothing moves.
  {name: 'connect', segs: [{a: 25.4, b: 29.4, rate: 1.2, dissolve: true}]},
  // The agent is part-way through its test of search, where the desk left it: it clears "Japan" and tries "Paris".
  {name: 'finish', segs: [{a: 42.8, b: 54.5, rate: 2, dissolve: true}, {a: 54.5, b: 66, rate: 5.2}]},
  // The second prompt, pasted on the Duo.
  {name: 'ask', segs: [{a: 71.2, b: 78.2, rate: 1.7}]},
  {name: 'favbuild', segs: [{a: 78.2, b: 94.4, rate: 6.5}]},
  // The agent's test of the filter: the waiting between its taps runs faster than the taps.
  {
    name: 'favtest',
    segs: [
      {a: 94.4, b: 96.5, rate: 1.4},
      {a: 96.5, b: 104.2, rate: 7},
      {a: 104.2, b: 111, rate: 2.6},
      {a: 111, b: 115, rate: 6},
      {a: 115, b: 121, rate: 2.6},
      {a: 121, b: 128.4, rate: 6},
      {a: 128.4, b: 139.5, rate: 3.2},
      {a: 139.5, b: 146.5, rate: 8},
      {a: 146.5, b: 150.8, rate: 2.4},
    ],
  },
  // The person's own check. 167.3 to 190.8 is a search field whose keyboard never came up, then nothing.
  {name: 'you', segs: [{a: 150.8, b: 167.3, rate: 1.7}]},
  {name: 'buildask', segs: [{a: 190.8, b: 198, rate: 1.8, dissolve: true}]},
  {name: 'building', segs: [{a: 198, b: 213.6, rate: 6.5}]},
  // "Build ready", Install, the iOS prompt, and the Home screen.
  {name: 'install', segs: [{a: 213.6, b: 220.5, rate: 1.15}]},
  // The installed app, beside the agent. 220.5 to 222.5 is the App Library.
  {name: 'real', segs: [{a: 222.5, b: 236.2, rate: 1.7, dissolve: true}, {a: 236.2, b: 250.3, rate: 2.4}]},
  {name: 'coda', segs: [{a: 250.3, b: 268.6, rate: 4.5}]},
]);
export const STORY = Math.ceil(OUT_CUT.total * 2) / 2;

// ───────────────────────────── Shared pieces ─────────────────────────────
// One layout all the way through: words in a column on the left, the hardware on the right, both on
// the film's own backdrop. No recording is ever shown full-frame.
const fill: React.CSSProperties = {width: '100%', height: '100%', objectFit: 'cover', display: 'block'};
const COL_X = 110;
const COL_W = 640;
const COL_Y = 330;
const HOME_Y = 794; // under the words: the Mac at home
const STAGE_CX = 1320;

type Cam = {x: number; y: number; s: number};
const mixCam = (a: Cam, b: Cam, p: number): Cam => ({s: a.s + (b.s - a.s) * p, x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p});

/** Words that rise in one by one at time `at` of the clock `t`. */
export const Words: React.FC<{t: number; at: number; text: string; style: React.CSSProperties; grad?: string[]}> = ({t, at, text, style, grad = []}) => (
  <div style={{display: 'flex', flexWrap: 'wrap', columnGap: '0.24em', ...style}}>
    {text.split(' ').map((w, i) => {
      const p = tw(t, at + i * 0.045, at + i * 0.045 + 0.7);
      const g = grad.includes(w);
      return (
        <span
          key={i}
          style={{
            display: 'inline-block',
            opacity: p,
            transform: `translateY(${(1 - p) * 0.45}em)`,
            filter: `blur(${(1 - p) * 8}px)`,
            ...(g ? {backgroundImage: GRAD, WebkitBackgroundClip: 'text', backgroundClip: 'text', color: 'transparent'} : {}),
          }}
        >
          {w}
        </span>
      );
    })}
  </div>
);

/**
 * One beat of the story, set in the column. Each is read in a second or two, so it is a label of a
 * word or two and one short line: a headline, or a few of the person's own words.
 */
export type BeatT = {from: number; to: number; label?: string; title?: string; quote?: string; grad?: string[]};
export const Beat: React.FC<{t: number; b: BeatT; top?: number; width?: number}> = ({t, b, top = COL_Y, width = COL_W}) => {
  if (t < b.from - 0.05 || t > b.to + 0.35) return null;
  const out = tw(t, b.to, b.to + 0.3, 1, 0, Easing.in(Easing.quad));
  return (
    <div style={{position: 'absolute', left: COL_X, top, width, opacity: out, transform: `translateY(${(1 - out) * -14}px)`}}>
      <div style={{height: 26, fontFamily: MONO, fontSize: 22, letterSpacing: '0.22em', textTransform: 'uppercase', color: C.cyan, marginBottom: 28, opacity: tw(t, b.from, b.from + 0.5)}}>{b.label}</div>
      {b.title && <Words t={t} at={b.from + 0.1} text={b.title} grad={b.grad} style={{fontFamily: FONT, fontWeight: 600, fontSize: 80, lineHeight: 1.04, letterSpacing: '-0.04em', color: C.text}} />}
      {b.quote && <Words t={t} at={b.from + 0.1} text={`“${b.quote}”`} style={{fontFamily: FONT, fontWeight: 500, fontSize: 58, lineHeight: 1.12, letterSpacing: '-0.03em', color: C.text}} />}
    </div>
  );
};

/** The three tools, and what each one gives you. */
const TOOLS: {name: string; gives: string}[] = [
  {name: 'UI automation', gives: 'Your agent tests its own work.'},
  {name: 'Mirror', gives: 'Your simulator, in your hand.'},
  {name: 'Builds', gives: 'The real app, on your phone.'},
];

// ───────────────────────────── The Mac ─────────────────────────────
// Nothing of the Mac's desktop is shown. Two parts of its recording (3600 × 2338) are lifted out and
// set on the film's own backdrop: the agent's conversation, in a window drawn here, and the
// simulator's screen, in a phone drawn here. Both start inside a drawn laptop.
/** A part of a recording's frame, as fractions of it. */
type Rect = {x0: number; y0: number; x1: number; y1: number};
/**
 * The conversation and the message field. It starts below the session's first exchange, a throwaway
 * message that a session needs before a phone can join it, and stops above the status line.
 */
const TALK: Rect = {x0: 0.1333, y0: 0.2994, x1: 0.5806, y1: 0.88};
/** The simulator's screen, inside the bezel the Mac drew round it. */
const SIM: Rect = {x0: 0.7169, y0: 0.1279, x1: 0.9306, y1: 0.8452};
const Crop: React.FC<{src: string; time: number; r: Rect}> = ({src, time, r}) => (
  <div style={{position: 'absolute', inset: 0, overflow: 'hidden'}}>
    <div style={{position: 'absolute', left: `${(-r.x0 / (r.x1 - r.x0)) * 100}%`, top: `${(-r.y0 / (r.y1 - r.y0)) * 100}%`, width: `${100 / (r.x1 - r.x0)}%`, height: `${100 / (r.y1 - r.y0)}%`}}>
      <VideoAt src={src} time={time} rate={SRC_RATE} style={{width: '100%', height: '100%', objectFit: 'fill', display: 'block'}} />
    </div>
  </div>
);

const TALK_W = 824;
const TALK_H = Math.round((TALK_W * ((TALK.y1 - TALK.y0) * 2338)) / ((TALK.x1 - TALK.x0) * 3600));
const BAR = 42;
/** The agent's window: the chrome is drawn, the conversation is the recording. */
const AgentWindow: React.FC<{m: number}> = ({m}) => (
  <div style={{width: TALK_W, height: TALK_H + BAR, borderRadius: 18, overflow: 'hidden', background: '#fefefe', boxShadow: '0 40px 110px rgba(0,0,0,0.55), 0 0 0 1px rgba(148,163,184,0.18)'}}>
    <div style={{height: BAR, display: 'flex', alignItems: 'center', padding: '0 16px', gap: 8, background: '#eef0f3', borderBottom: '1px solid #dfe3e8'}}>
      {['#FF5F57', '#FEBC2E', '#28C840'].map((c) => (
        <div key={c} style={{width: 12, height: 12, borderRadius: 6, background: c}} />
      ))}
      <div style={{flex: 1, textAlign: 'center', fontFamily: FONT, fontWeight: 500, fontSize: 15, color: '#5b6472', marginRight: 52}}>Your agent · Trips</div>
    </div>
    <div style={{position: 'relative', width: TALK_W, height: TALK_H}}>
      <Crop src={MAC_SRC} time={Math.max(0, m - MAC_T0)} r={TALK} />
    </div>
  </div>
);
const PHONE_H = 680;
const SIM_ASPECT = ((SIM.x1 - SIM.x0) * 3600) / ((SIM.y1 - SIM.y0) * 2338);
// The simulator's screen has rounder corners than the drawn phone's default; the body is drawn to match.
const PHONE_CORNER = 0.09;
const SimPhone: React.FC<{m: number}> = ({m}) => (
  <Phone height={PHONE_H} aspect={SIM_ASPECT} corner={PHONE_CORNER} island={false}>
    <Crop src={MAC_SRC} time={Math.max(0, m - MAC_T0)} r={SIM} />
  </Phone>
);

const LAP_W = 1180;
const LAP_SX = 54; // the screen's corner inside the laptop
const LAP_SY = 17;
const LAP_SW = 1072;
const LAP_SH = 696;
const Laptop: React.FC = () => (
  <div style={{width: LAP_W, height: 760, position: 'relative'}}>
    <div
      style={{
        position: 'absolute',
        left: LAP_SX - 17,
        top: 0,
        width: LAP_SW + 28,
        height: LAP_SH + 28,
        borderRadius: 26,
        background: '#0b0d12',
        border: '3px solid #3a4049',
        boxShadow: '0 40px 120px rgba(0,0,0,0.6), 0 0 80px rgba(34,211,238,0.08)',
      }}
    />
    <div style={{position: 'absolute', left: LAP_SX, top: LAP_SY, width: LAP_SW, height: LAP_SH, borderRadius: 10, overflow: 'hidden', background: 'radial-gradient(900px 600px at 25% 20%, #17324a 0%, #0d1626 55%, #0a0f1a 100%)'}}>
      <div style={{height: 28, background: 'rgba(255,255,255,0.06)', display: 'flex', alignItems: 'center', padding: '0 16px', gap: 20, fontFamily: FONT, fontSize: 13, color: 'rgba(241,245,249,0.55)'}}>
        <span style={{color: 'rgba(241,245,249,0.9)', fontWeight: 600}}>Agent</span>
        <span>File</span>
        <span>Edit</span>
        <span>View</span>
        <span>Window</span>
      </div>
    </div>
    <div style={{position: 'absolute', left: 0, top: LAP_SH + 32, width: LAP_W, height: 26, borderRadius: '6px 6px 22px 22px', background: 'linear-gradient(180deg, #6a717d 0%, #2b3038 45%, #14171c 100%)'}} />
    <div style={{position: 'absolute', left: LAP_W / 2 - 90, top: LAP_SH + 32, width: 180, height: 10, borderRadius: '0 0 12px 12px', background: '#14171c'}} />
  </div>
);

// Where the two parts sit: on the laptop's screen, or lifted out of it onto the stage.
const PHONE_W = PHONE_H * (0.962 * SIM_ASPECT + 0.038); // the body's width in <Phone>
const STAGE_X = 670;
const STAGE_TALK: Cam = {x: STAGE_X, y: (1080 - TALK_H - BAR) / 2, s: 1};
const STAGE_SIM: Cam = {x: STAGE_X + TALK_W + 40, y: (1080 - PHONE_H) / 2, s: 1};
const onLaptop = (l: Cam) => ({
  talk: {x: l.x + (LAP_SX + 48) * l.s, y: l.y + (LAP_SY + 84) * l.s, s: 0.72 * l.s},
  sim: {x: l.x + (LAP_SX + LAP_SW - 60 - PHONE_W * 0.87) * l.s, y: l.y + (LAP_SY + 62) * l.s, s: 0.87 * l.s},
});
const LAP_BIG: Cam = {s: 0.9, x: STAGE_CX - (LAP_W * 0.9) / 2, y: 198};
const MINI = 0.35;
const LAP_MINI: Cam = {s: MINI, x: COL_X, y: HOME_Y};

/** The Mac. `lift` 0: the laptop, with the two parts on its screen. `lift` 1: the laptop gone and the two parts on the stage. */
const MacStage: React.FC<{m: number; lap: Cam; lift: number; o?: number}> = ({m, lap, lift, o = 1}) => {
  if (o <= 0) return null;
  const on = onLaptop(lap);
  const talk = mixCam(on.talk, STAGE_TALK, lift);
  const sim = mixCam(on.sim, STAGE_SIM, lift);
  const place = (c: Cam): React.CSSProperties => ({position: 'absolute', left: c.x, top: c.y, transform: `scale(${c.s})`, transformOrigin: '0 0'});
  return (
    <div style={{position: 'absolute', inset: 0, opacity: o}}>
      <div style={{...place(lap), opacity: tw(lift, 0.15, 0.85, 1, 0, (x) => x)}}>
        <Laptop />
      </div>
      <div style={place(talk)}>
        <AgentWindow m={m} />
      </div>
      <div style={place(sim)}>
        <SimPhone m={m} />
      </div>
    </div>
  );
};

/** One tool's card: its name and what it gives you. `u` is the card's own clock. */
export const ToolCard: React.FC<{i: number; u: number; dur: number; dots?: boolean; label?: string}> = ({i, u, dur, dots = true, label}) => {
  const k = TOOLS[i];
  // In fast, so that nearly all of the card's time is for reading it.
  const p = tw(u, 0, 0.22);
  const o = Math.min(p, tw(u, dur - 0.12, dur, 1, 0, Easing.in(Easing.quad)));
  return (
    <AbsoluteFill style={{opacity: o, alignItems: 'center', justifyContent: 'center', transform: `scale(${1.06 - 0.06 * p + 0.02 * (u / dur)})`}}>
      <div style={{fontFamily: MONO, fontSize: 30, letterSpacing: '0.26em', textTransform: 'uppercase', color: C.cyan, marginBottom: 34}}>{label ?? k.name}</div>
      <div style={{fontFamily: FONT, fontWeight: 600, fontSize: 104, lineHeight: 1.04, letterSpacing: '-0.04em', color: C.text, textAlign: 'center', maxWidth: 1600}}>{k.gives}</div>
      {dots && (
        <div style={{display: 'flex', gap: 14, marginTop: 64}}>
          {TOOLS.map((_, n) => (
            <div key={n} style={{width: n === i ? 44 : 12, height: 6, borderRadius: 3, background: C.cyan, opacity: n === i ? 1 : 0.25}} />
          ))}
        </div>
      )}
    </AbsoluteFill>
  );
};

// ───────────────────────────── 0. Title ─────────────────────────────
// What AXe is, then its three tools, one card each, on the beat.
const NAME = 3.0;
const EACH = 2.0; // one bar of the music each, so every card lands on a downbeat
export const TITLE = NAME + TOOLS.length * EACH;
export const Title: React.FC = () => {
  const t = useT();
  const icon = tw(t, 0.15, 1.4);
  const glow = 0.5 + 0.5 * Math.sin(t * 2.2);
  const a = Math.min(tw(t, 0, 0.4, 0, 1, Easing.out(Easing.quad)), tw(t, NAME - 0.3, NAME, 1, 0, Easing.in(Easing.quad)));
  return (
    <AbsoluteFill>
      <AbsoluteFill style={{opacity: a, transform: `scale(${tw(t, NAME - 0.3, NAME, 1, 1.04, Easing.in(Easing.quad))})`, alignItems: 'center', justifyContent: 'center'}}>
        <div style={{display: 'flex', alignItems: 'center', gap: 56, transform: `translateY(-70px) scale(${tw(t, 0, NAME, 0.97, 1.03, (x) => x)})`}}>
          <Img
            src={staticFile('icon.png')}
            style={{
              width: 280,
              height: 280,
              opacity: icon,
              transform: `scale(${0.7 + icon * 0.3}) rotate(${(1 - icon) * -8}deg)`,
              filter: `blur(${(1 - icon) * 16}px) drop-shadow(0 0 ${30 + glow * 30}px rgba(34,211,238,${0.35 + glow * 0.2}))`,
            }}
          />
          <Img src={staticFile('axe-text.png')} style={{height: 176, display: 'block', opacity: tw(t, 0.5, 1.4), transform: `translateX(${tw(t, 0.5, 1.5, 40, 0)}px)`, filter: `blur(${tw(t, 0.5, 1.3, 12, 0)}px)`}} />
        </div>
        <div style={{position: 'absolute', top: 720, width: '100%', display: 'flex', justifyContent: 'center'}}>
          <Words t={t} at={1.2} text="The iOS toolbox for agents." grad={['toolbox']} style={{fontFamily: FONT, fontWeight: 500, fontSize: 62, letterSpacing: '-0.025em', color: C.text, justifyContent: 'center'}} />
        </div>
      </AbsoluteFill>
      {TOOLS.map((k, i) => {
        const u = t - NAME - i * EACH;
        if (u < -0.02 || u > EACH + 0.02) return null;
        return <ToolCard key={k.name} i={i} u={u} dur={EACH} />;
      })}
    </AbsoluteFill>
  );
};

// ───────────────────────────── 1. At the desk ─────────────────────────────
const LEAD = 2.6; // the laptop, then its two parts lift out
export const DESK = Math.ceil((LEAD + DESK_CUT.total) * 2) / 2;
const deskM = (t: number) => DESK_CUT.srcAt(Math.max(0, t - LEAD)).src;
export const Desk: React.FC = () => {
  const t = useT();
  const o = tw(t, 0, 0.6, 0, 1, Easing.out(Easing.quad));
  const m = deskM(t);
  const P = DESK_CUT.at;
  const E = DESK_CUT.end;
  const D = (st: number) => LEAD + st;
  const beats: BeatT[] = [
    {from: 0.2, to: D(P.ask) + 0.5, label: 'At your desk', title: 'Works with any agent.', grad: ['any', 'agent.']},
    {from: D(P.ask) + 0.9, to: D(E.ask) - 0.1, label: 'You ask', quote: 'Add a search field…'},
    {from: D(P.code) + 0.25, to: D(E.code) - 0.05, title: 'Your agent writes the code.'},
    {from: D(P.test) + 0.3, to: DESK + 1, label: 'UI automation', title: 'Then tests it with AXe.', grad: ['AXe.']},
  ];
  return (
    <AbsoluteFill style={{opacity: o}}>
      <div style={{position: 'absolute', inset: 0, transform: `translateY(${tw(t, 0, 1.1, 40, 0)}px)`}}>
        <MacStage m={m} lap={LAP_BIG} lift={tw(t, 1.5, 2.8, 0, 1, inOut)} />
      </div>
      {beats.map((b) => (
        <Beat key={b.from} t={t} b={b} top={380} width={520} />
      ))}
    </AbsoluteFill>
  );
};

// ───────────────────────────── 2. Out, with the Duo ─────────────────────────────
const GO = 4.0; // the Mac goes back into its laptop and shrinks away; the folded Duo travels
const UNFOLD = 3.0; // it turns and opens
const T0 = GO + UNFOLD; // story time zero, in scene seconds
export const OUT = T0 + STORY + 0.5;

const SCREEN_H = 700;
const INNER_W = (SCREEN_H * 951) / 669;
const BEZ = SCREEN_H * 0.028; // bezel + band, as in <Duo>
const BODY_W = INNER_W / 2 + BEZ;
const BODY_H = SCREEN_H + 2 * BEZ;

const LockScreen: React.FC = () => (
  <div style={{width: '100%', height: '100%', background: 'linear-gradient(160deg, #1b2a4a 0%, #0c1220 55%, #2a1740 100%)', display: 'flex', flexDirection: 'column', alignItems: 'center'}}>
    <div style={{fontFamily: FONT, fontSize: 30, color: 'rgba(255,255,255,0.85)', marginTop: '22%'}}>Wednesday 25 November</div>
    <div style={{fontFamily: FONT, fontWeight: 600, fontSize: 150, lineHeight: 1, color: '#fff', letterSpacing: '-0.04em', marginTop: 6}}>9:41</div>
  </div>
);

/** A blurred copy of one part of the Duo's picture, laid over that part. */
const Blur: React.FC<{src: number; x: number; y: number; w: number; h: number; o: number; r?: number}> = ({src, x, y, w, h, o, r = 40}) => {
  if (o <= 0) return null;
  return (
    <div style={{position: 'absolute', left: x * INNER_W, top: y * SCREEN_H, width: w * INNER_W, height: h * SCREEN_H, overflow: 'hidden', borderRadius: r, opacity: o}}>
      <div style={{position: 'absolute', left: -x * INNER_W, top: -y * SCREEN_H, width: INNER_W, height: SCREEN_H, filter: 'blur(16px)'}}>
        <VideoAt src={DUO_SRC} time={src} rate={SRC_RATE} style={fill} />
      </div>
    </div>
  );
};

/** What the Duo's inner screen shows: the recording, the blurs, and the dissolve at a cut. */
const DuoScreen: React.FC<{st: number}> = ({st}) => {
  const {src, from, mix} = OUT_CUT.srcAt(Math.max(0, st));
  return (
    <>
      <VideoAt src={DUO_SRC} time={src} rate={SRC_RATE} style={{...fill, position: 'absolute', inset: 0}} />
      {/* The Home screen's widgets and badges, until the agent's app has opened over them. */}
      {src < 1.1 && <Blur src={src} x={0.03} y={0.05} w={0.42} h={0.9} o={tw(src, 0.7, 1.0, 1, 0, (x) => x)} />}
      {/* A paste notice that names a developer tool. */}
      {src > 194.6 && src < 198.5 && <Blur src={src} x={0.0} y={0.0} w={0.3} h={0.1} o={1} r={0} />}
      {from !== undefined && mix < 1 && (
        <div style={{position: 'absolute', inset: 0, opacity: 1 - mix}}>
          <VideoAt src={DUO_SRC} time={from} rate={SRC_RATE} style={fill} />
        </div>
      )}
    </>
  );
};

// The simulator at each end of the link: the phone on the mini Mac's screen, and its picture in AXe Mirror on the Duo.
const SIM_HOME = (() => {
  const c = onLaptop(LAP_MINI).sim;
  return {x: c.x, y: c.y, w: PHONE_W * c.s, h: PHONE_H * c.s};
})();
/** The mirrored simulator's place in the Duo recording, as fractions of its frame. */
const MIRROR: Rect = {x0: 0.565, y0: 0.0, x1: 0.873, y1: 0.952};
const SIM_DUO = {
  x: STAGE_CX - INNER_W / 2 + MIRROR.x0 * INNER_W,
  y: 540 - SCREEN_H / 2 + MIRROR.y0 * SCREEN_H,
  w: (MIRROR.x1 - MIRROR.x0) * INNER_W,
  h: (MIRROR.y1 - MIRROR.y0) * SCREEN_H,
};
// From the Mac's simulator, under the Duo, up into its mirror.
const LINK = `M ${SIM_HOME.x + SIM_HOME.w + 8} ${SIM_HOME.y + SIM_HOME.h * 0.55} C ${SIM_HOME.x + 420} ${SIM_HOME.y + SIM_HOME.h * 0.55 + 40}, ${SIM_DUO.x + SIM_DUO.w / 2 - 20} 1040, ${SIM_DUO.x + SIM_DUO.w / 2 - 20} ${540 + BODY_H / 2 + 6}`;
const LINK_BACK = `M ${SIM_HOME.x + SIM_HOME.w + 8} ${SIM_HOME.y + SIM_HOME.h * 0.55 + 14} C ${SIM_HOME.x + 420} ${SIM_HOME.y + SIM_HOME.h * 0.55 + 62}, ${SIM_DUO.x + SIM_DUO.w / 2 + 4} 1062, ${SIM_DUO.x + SIM_DUO.w / 2 + 4} ${540 + BODY_H / 2 + 6}`;

export const Out: React.FC = () => {
  const t = useT();
  const st = t - T0; // story time
  const P = OUT_CUT.at;
  const E = OUT_CUT.end;
  const S = OUT_CUT.storyOf;
  const B = (s: number) => T0 + s; // story time, on the scene's clock
  const {src} = OUT_CUT.srcAt(Math.max(0, st));

  // The Mac: its two parts go back onto the laptop, which shrinks into the column and waits there.
  const lap = mixCam(LAP_BIG, LAP_MINI, tw(t, 0.9, 2.5, 0, 1, inOut));
  const band = (a: number, b: number, d = 0.5) => Math.min(tw(st, a, a + d), tw(st, b, b + 0.35, 1, 0));
  const home = 1; // the Mac stays in the corner for the whole time away
  // The link between the two: drawn once the Duo is connected, gone once the app is on the Duo itself.
  const link = Math.min(tw(st, S(29.0), S(29.0) + 0.6), tw(st, S(215.6), S(216.4), 1, 0));
  const touching = band(P.you + 0.3, E.you - 0.2);
  const mirrorClear = Math.min(tw(st, S(72.2), S(72.8), 1, 0) + tw(st, S(77.0), S(77.6)), tw(st, S(191.6), S(192.2), 1, 0) + tw(st, S(196.2), S(196.8)));
  // It holds just short of its next step while the Duo is opened. From then on it is the Mac's own
  // recording of the same moment the Duo shows.
  const m = st < P.finish ? Math.min(91.2, 90.8 + t * 0.25) : src + MAC_LAG;

  // The Duo: travels folded, then turns and opens.
  const travel = tw(t, 1.6, GO, 0, 1, inOut);
  const open = tw(t, GO + 0.2, GO + 2.3, 0, 1, inOut);
  const settle = tw(t, GO, T0, 0, 1, inOut);
  const scale = st > 0 ? 1 : 0.5 + 0.08 * travel + (1 - 0.58) * settle;
  const rotY = st > 0 ? 0 : -62 + 34 * travel + 28 * settle + Math.sin(Math.min(1, open) * Math.PI) * 16;
  const rotX = st > 0 ? 0 : 10 - 10 * settle;
  const rotZ = st > 0 ? 0 : -6 + 6 * settle;
  const cx = 1640 + (1420 - 1640) * travel + (STAGE_CX - 1420) * settle;
  const cy = 560 - 30 * travel + (540 - 530) * settle;
  const appear = tw(t, 1.6, 2.3);
  const exit = tw(t, OUT - 0.5, OUT, 1, 0, Easing.in(Easing.quad));

  // The two ends are picked out when the simulator first arrives on the Duo, and for the person's own check.
  const same = Math.max(band(P.finish + 0.2, P.finish + 4.2), band(P.you + 0.2, E.you - 0.1));

  const beats: BeatT[] = [
    {from: 0.5, to: GO + 0.6, title: 'You head out.'},
    {from: GO + 1.0, to: B(P.open) + 3.0, title: 'Open your phone.'},
    {from: B(P.open) + 3.4, to: B(E.open) - 0.1, title: 'Your agent. Your simulator. Side by side.'},
    {from: B(P.connect) + 0.25, to: B(E.connect) - 0.1, label: 'Mirror', title: 'Connect to your Mac.'},
    {from: B(P.finish) + 0.25, to: B(E.finish) - 0.1, label: 'Mirror', title: 'Same simulator. Live.', grad: ['Live.']},
    {from: B(P.ask) + 0.25, to: B(E.ask) - 0.1, label: 'You ask', quote: 'Add a favourites filter…'},
    {from: B(P.favbuild) + 0.25, to: B(E.favbuild) - 0.05, title: 'Your agent builds it.'},
    {from: B(P.favtest) + 0.3, to: B(E.favtest) - 0.1, label: 'UI automation', title: 'And tests it with AXe.', grad: ['AXe.']},
    {from: B(P.you) + 0.25, to: B(E.you) - 0.1, label: 'Mirror', title: 'Your turn.', grad: ['turn.']},
    {from: B(P.buildask) + 0.25, to: B(E.buildask) - 0.1, label: 'You ask', quote: 'Make me a build for my phone.'},
    {from: B(P.building) + 0.25, to: B(E.building) - 0.05, label: 'Builds', title: 'AXe builds and signs it.'},
    {from: B(P.install) + 0.3, to: B(E.install) - 0.1, label: 'Builds', title: 'Tap Install.', grad: ['Install.']},
    {from: B(P.real) + 0.4, to: B(E.real) - 0.1, label: 'Builds', title: 'The real app. On your phone.', grad: ['real', 'app.']},
    {from: B(P.coda) + 0.25, to: OUT, label: 'You say', quote: 'Looks and works great.'},
  ];

  return (
    <AbsoluteFill style={{opacity: exit}}>
      <MacStage m={m} lap={lap} lift={tw(t, 0, 1.2, 1, 0, inOut)} o={home} />
      {/* Where each one is. */}
      <div style={{position: 'absolute', left: COL_X, top: HOME_Y - 34, fontFamily: MONO, fontSize: 18, letterSpacing: '0.22em', textTransform: 'uppercase', color: C.cyan, opacity: tw(t, 2.3, 2.9)}}>At home</div>
      <div style={{position: 'absolute', left: STAGE_CX - BODY_W, width: BODY_W * 2, top: 540 - BODY_H / 2 - 42, textAlign: 'right', fontFamily: MONO, fontSize: 18, letterSpacing: '0.22em', textTransform: 'uppercase', color: C.cyan, opacity: tw(st, 0.2, 0.9)}}>Away</div>
      {/* One simulator: its picture goes out to the Duo, and touches come back. */}
      {link > 0 && (
        <div style={{position: 'absolute', inset: 0, opacity: link}}>
          <svg width={1920} height={1080} style={{position: 'absolute', inset: 0}}>
            <path d={LINK} stroke={C.cyan} strokeOpacity={0.35 + 0.5 * same} strokeWidth={3} strokeDasharray="3 13" strokeDashoffset={-t * 46} strokeLinecap="round" fill="none" />
            <path d={LINK_BACK} stroke={C.purple} strokeOpacity={0.9 * touching} strokeWidth={3} strokeDasharray="3 13" strokeDashoffset={t * 46} strokeLinecap="round" fill="none" />
          </svg>
          <div style={{position: 'absolute', left: SIM_HOME.x - 5, top: SIM_HOME.y - 5, width: SIM_HOME.w + 10, height: SIM_HOME.h + 10, borderRadius: 20, border: `2px solid ${C.cyan}`, boxShadow: '0 0 22px rgba(34,211,238,0.55)', opacity: same}} />
        </div>
      )}
      <div style={{position: 'absolute', left: cx - BODY_W, top: cy - BODY_H / 2, transform: `scale(${scale})`, transformOrigin: '50% 50%', opacity: appear}}>
        <Duo screenH={SCREEN_H} angle={open * 180} rotateX={rotX} rotateY={rotY} rotateZ={rotZ} glare={false} outer={<LockScreen />} inner={<DuoScreen st={st} />} />
      </div>
      {/* The same simulator, at the Duo's end. Hidden while a keyboard or a sheet covers it. */}
      <div style={{position: 'absolute', left: SIM_DUO.x - 4, top: SIM_DUO.y - 4, width: SIM_DUO.w + 8, height: SIM_DUO.h + 8, borderRadius: 10, border: `2px solid ${C.cyan}`, boxShadow: '0 0 22px rgba(34,211,238,0.55)', opacity: link * mirrorClear * same}} />
      {beats.map((b) => (
        <Beat key={b.from} t={t} b={b} />
      ))}
    </AbsoluteFill>
  );
};

// ───────────────────────────── 3. End card ─────────────────────────────
export const END = 7.0;
export const End: React.FC = () => {
  const t = useT();
  const glow = 0.5 + 0.5 * Math.sin(t * 2.2);
  const cmd = 'brew install cameroncooke/axe/axe';
  const n = Math.round(tw(t, 1.8, 2.7, 0, cmd.length, (x) => x));
  return (
    <AbsoluteFill style={{opacity: Math.min(tw(t, 0, 0.5, 0, 1, Easing.out(Easing.quad)), tw(t, END - 0.9, END - 0.1, 1, 0, Easing.in(Easing.quad)))}}>
      <AbsoluteFill style={{alignItems: 'center', justifyContent: 'center'}}>
        <div style={{display: 'flex', alignItems: 'center', gap: 44, transform: 'translateY(-230px)'}}>
          <Img src={staticFile('icon.png')} style={{width: 180, height: 180, opacity: tw(t, 0.1, 1.0), transform: `scale(${tw(t, 0.1, 1.2, 0.8, 1, outExpo)})`, filter: `drop-shadow(0 0 ${26 + glow * 26}px rgba(34,211,238,0.45))`}} />
          <Img src={staticFile('axe-text.png')} style={{height: 124, display: 'block', opacity: tw(t, 0.3, 1.2)}} />
        </div>
        <div style={{position: 'absolute', top: 430, width: '100%', display: 'flex', justifyContent: 'center'}}>
          <Rise text="Leave your desk. Keep building." at={0.7} style={{fontFamily: FONT, fontWeight: 600, fontSize: 76, color: C.text, letterSpacing: '-0.03em', justifyContent: 'center'}} gradientWords={['Keep', 'building.']} />
        </div>
        <Fade at={1.3} style={{position: 'absolute', top: 548, width: '100%', textAlign: 'center'}}>
          <div style={{fontFamily: FONT, fontSize: 34, color: C.sub}}>The iOS toolbox for agents.</div>
        </Fade>
        <div style={{position: 'absolute', top: 660, width: '100%', display: 'flex', justifyContent: 'center', opacity: tw(t, 1.6, 2.1)}}>
          <div style={{fontFamily: MONO, fontSize: 34, color: C.text, padding: '22px 38px', borderRadius: 20, background: 'rgba(12,16,23,0.85)', border: '1px solid rgba(34,211,238,0.35)', boxShadow: '0 0 50px rgba(34,211,238,0.12)', whiteSpace: 'pre'}}>
            <span style={{color: C.cyan}}>❯ </span>
            {cmd.slice(0, n)}
            <span style={{opacity: 0}}>{cmd.slice(n)}</span>
          </div>
        </div>
        <Fade at={2.8} style={{position: 'absolute', top: 810, width: '100%', textAlign: 'center'}}>
          <div style={{fontFamily: FONT, fontSize: 32, color: C.text}}>AXe Mirror for iPhone and iPad: free on the App Store</div>
          <div style={{fontFamily: FONT, fontSize: 30, color: C.sub, marginTop: 12, letterSpacing: '0.02em'}}>axe-cli.com</div>
        </Fade>
        <Fade at={3.4} y={0} style={{position: 'absolute', bottom: 40, width: '100%', textAlign: 'center'}}>
          <div style={{fontFamily: FONT, fontSize: 17, color: C.muted}}>One take, recorded on a Mac and an iPhone Duo. Shown faster than real time, with waiting cut. Device bodies illustrated.</div>
        </Fade>
      </AbsoluteFill>
    </AbsoluteFill>
  );
};

export const JOURNEY: [string, number, React.FC][] = [
  ['Title', TITLE, Title],
  ['At the desk', DESK, Desk],
  ['Out with the Duo', OUT, Out],
  ['End card', END, End],
];
/** Where each beat of the story starts, in seconds from the start of the film (for the music). */
export const JOURNEY_CUTS = [
  TITLE,
  TITLE + DESK,
  TITLE + DESK + GO,
  TITLE + DESK + T0 + OUT_CUT.at.finish,
  TITLE + DESK + T0 + OUT_CUT.at.ask,
  TITLE + DESK + T0 + OUT_CUT.at.you,
  TITLE + DESK + T0 + OUT_CUT.at.buildask,
  TITLE + DESK + T0 + OUT_CUT.at.real,
  TITLE + DESK + OUT,
];

// ───────────────────────────── The short films ─────────────────────────────
// One per tool, for that tool's page: its card, then the parts of the tour that show it. Times are
// seconds in the tour. Each part is a whole number of half seconds, for the music.
export const CLIP_CARD = 2.0;
export const CLIPS: {id: string; tool: number; parts: [number, number][]}[] = [
  // The desk: the request, the code, the test.
  {id: 'ClipAutomation', tool: 0, parts: [[TITLE, TITLE + DESK]]},
  // The Duo opens beside the agent and connects; then the person's own turn in the mirror.
  {id: 'ClipMirror', tool: 1, parts: [[TITLE + DESK + T0, TITLE + DESK + T0 + 14.5], [TITLE + DESK + T0 + 40.5, TITLE + DESK + T0 + 49.5]]},
  // The request for a build, the install, and the app itself.
  {id: 'ClipBuilds', tool: 2, parts: [[TITLE + DESK + T0 + 50.5, TITLE + DESK + T0 + 70.0]]},
];
export const clipLength = (c: (typeof CLIPS)[number]) => CLIP_CARD + c.parts.reduce((a, [x, y]) => a + (y - x), 0);

/** The tour's scenes, with no backdrop or sound: other films cut their parts out of this. */
export const JourneyScenes: React.FC = () => {
  let at = 0;
  return (
    <>
      {JOURNEY.map(([name, dur, Comp]) => {
        const from = at;
        at += dur;
        return (
          <Sequence key={name} name={name} from={Math.round(from * 60)} durationInFrames={Math.round(dur * 60)}>
            <Comp />
          </Sequence>
        );
      })}
    </>
  );
};
