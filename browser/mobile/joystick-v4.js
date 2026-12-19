/* Astra Web Mobile v4 — Circular Analog Multitouch Joystick
 * True Pointer Events multitouch (independent of canvas taps for simultaneous walk + cast),
 * floating center inside inner radius + instant directional tap outside inner radius,
 * weighted 8-way sectors (54 deg cardinal / 36 deg diagonal), +/-6 deg hysteresis,
 * 0.20/0.14 deadzone, visual SVG arc + arrow feedback, AstraBrowser.keyboardPolicy release
 * guarantee, and zero stuck keys.
 */
(() => {
  'use strict';

  const root = document.documentElement;
  const stick = document.getElementById('astra-mobile-stick');
  const canvas = document.getElementById('canvas');
  const vkb = document.getElementById('astra-virtual-keyboard');
  if (!stick || !canvas) return;

  const knob = stick.querySelector('.stick-knob');
  const arcPath = document.getElementById('astra-stick-arc');
  const arrows = Array.from(stick.querySelectorAll('.dir-arrow'));

  // Exact Numpad code + key pairs required by AstraClient WASM 8-way walk bindings
  const DIRECTIONS = {
    N:  { code: 'Numpad8', key: 'ArrowUp',    angle: -90,  arrows: ['N'] },
    NE: { code: 'Numpad9', key: 'PageUp',     angle: -45,  arrows: ['N', 'E'] },
    E:  { code: 'Numpad6', key: 'ArrowRight', angle: 0,    arrows: ['E'] },
    SE: { code: 'Numpad3', key: 'PageDown',   angle: 45,   arrows: ['S', 'E'] },
    S:  { code: 'Numpad2', key: 'ArrowDown',  angle: 90,   arrows: ['S'] },
    SW: { code: 'Numpad1', key: 'End',        angle: 135,  arrows: ['S', 'W'] },
    W:  { code: 'Numpad4', key: 'ArrowLeft',  angle: 180,  arrows: ['W'] },
    NW: { code: 'Numpad7', key: 'Home',       angle: -135, arrows: ['N', 'W'] }
  };

  // Weighted sector tuning (54 deg cardinal / 36 deg diagonal) + hysteresis + deadzone
  const CARDINAL_HALF_DEG = 27;
  const HYSTERESIS_DEG = 6;
  const DEADZONE_ENTER = 0.20;
  const DEADZONE_EXIT = 0.14;
  const INNER_FLOAT_RATIO = 0.46;

  let activePointerId = null;
  let originX = 0;
  let originY = 0;
  let baseRadius = 56;
  let maxKnobOffset = 34;
  let activeDir = null;
  let inGame = false;
  let chatFocused = false;
  let sendingRelease = false;

  const portraitQuery = window.matchMedia('(orientation: portrait)');

  if (window.AstraBrowser && typeof window.AstraBrowser.keyboardPolicy === 'function') {
    const origPolicy = window.AstraBrowser.keyboardPolicy;
    window.AstraBrowser.keyboardPolicy = function (event, mapped) {
      // Allow a cancelled gesture to release the held virtual walk key even if an HTML input took focus.
      if (sendingRelease && mapped) return 1;
      return origPolicy.call(this, event, mapped);
    };
  }

  function emitKey(type, dirKey) {
    const spec = DIRECTIONS[dirKey];
    if (!spec) return;
    window.dispatchEvent(new KeyboardEvent(type, {
      code: spec.code,
      key: spec.key,
      location: 3,
      bubbles: true,
      cancelable: true
    }));
  }

  function buildArcSvgPath(centerDeg) {
    if (centerDeg == null) return '';
    const span = 24;
    const rOuter = 51;
    const rInner = 34;
    const a1 = (centerDeg - span) * Math.PI / 180;
    const a2 = (centerDeg + span) * Math.PI / 180;
    const cx = 60, cy = 60;
    const x1 = (cx + rOuter * Math.cos(a1)).toFixed(1);
    const y1 = (cy + rOuter * Math.sin(a1)).toFixed(1);
    const x2 = (cx + rOuter * Math.cos(a2)).toFixed(1);
    const y2 = (cy + rOuter * Math.sin(a2)).toFixed(1);
    const x3 = (cx + rInner * Math.cos(a2)).toFixed(1);
    const y3 = (cy + rInner * Math.sin(a2)).toFixed(1);
    const x4 = (cx + rInner * Math.cos(a1)).toFixed(1);
    const y4 = (cy + rInner * Math.sin(a1)).toFixed(1);
    return `M ${x1} ${y1} A ${rOuter} ${rOuter} 0 0 1 ${x2} ${y2} L ${x3} ${y3} A ${rInner} ${rInner} 0 0 0 ${x4} ${y4} Z`;
  }

  function updateVisuals(dx, dy, dirKey) {
    if (knob) {
      knob.style.transform = (dx === 0 && dy === 0)
        ? 'translate3d(0, 0, 0)'
        : `translate3d(${dx.toFixed(1)}px, ${dy.toFixed(1)}px, 0)`;
    }
    const spec = dirKey ? DIRECTIONS[dirKey] : null;
    if (arcPath) {
      arcPath.setAttribute('d', spec ? buildArcSvgPath(spec.angle) : '');
    }
    const lit = spec ? spec.arrows : [];
    for (const arrow of arrows) {
      arrow.classList.toggle('lit', lit.includes(arrow.dataset.dir));
    }
  }

  // A physical numpad shares the key codes of the stick. While one source still
  // holds a direction, the other one letting go must not stop the walk.
  const physicalKeys = new Set();
  window.addEventListener('keydown', (event) => {
    if (event.isTrusted && event.code) physicalKeys.add(event.code);
  }, true);
  window.addEventListener('keyup', (event) => {
    if (!event.isTrusted) return;
    physicalKeys.delete(event.code);
    if (activeDir && DIRECTIONS[activeDir].code === event.code) event.stopImmediatePropagation();
  }, true);
  window.addEventListener('blur', () => physicalKeys.clear());

  function setDirection(nextDir) {
    if (nextDir === activeDir) return;
    if (activeDir && !physicalKeys.has(DIRECTIONS[activeDir].code)) {
      sendingRelease = true;
      try { emitKey('keyup', activeDir); }
      finally { sendingRelease = false; }
    }
    activeDir = nextDir;
    if (activeDir) emitKey('keydown', activeDir);
  }

  function angleDiffDeg(a, b) {
    let d = (a - b) % 360;
    if (d > 180) d -= 360;
    if (d < -180) d += 360;
    return Math.abs(d);
  }

  function classifyDirection(dx, dy) {
    const dist = Math.hypot(dx, dy);
    const ratio = dist / Math.max(1, maxKnobOffset);
    const threshold = activeDir ? DEADZONE_EXIT : DEADZONE_ENTER;
    if (ratio < threshold) return null;

    const deg = Math.atan2(dy, dx) * 180 / Math.PI; // -180..180, 0 = E, -90 = N, 90 = S

    if (activeDir && DIRECTIONS[activeDir]) {
      const isCardinal = activeDir.length === 1;
      const halfSpan = isCardinal ? CARDINAL_HALF_DEG : (45 - CARDINAL_HALF_DEG);
      if (angleDiffDeg(deg, DIRECTIONS[activeDir].angle) <= halfSpan + HYSTERESIS_DEG) {
        return activeDir;
      }
    }

    const norm = ((deg % 360) + 360) % 360; // 0 = E, 90 = S, 180 = W, 270 = N
    const c = CARDINAL_HALF_DEG;
    if (norm < c || norm >= 360 - c) return 'E';
    if (norm < 90 - c) return 'SE';
    if (norm <= 90 + c) return 'S';
    if (norm < 180 - c) return 'SW';
    if (norm <= 180 + c) return 'W';
    if (norm < 270 - c) return 'NW';
    if (norm <= 270 + c) return 'N';
    return 'NE';
  }

  function releaseAll() {
    const held = activePointerId;
    activePointerId = null;
    stick.classList.remove('is-active');
    setDirection(null);
    if (held !== null && stick.hasPointerCapture && stick.hasPointerCapture(held)) {
      try { stick.releasePointerCapture(held); } catch (_) {}
    }
    updateVisuals(0, 0, null);
  }

  function isModalOpen() {
    return root.hasAttribute('data-astra-modal-open');
  }

  function handleMove(clientX, clientY) {
    if (chatFocused || !inGame || portraitQuery.matches || isModalOpen()) {
      releaseAll();
      return;
    }
    let dx = clientX - originX;
    let dy = clientY - originY;
    const dist = Math.hypot(dx, dy);

    // Gentle floating follow when thumb drags beyond the outer rim
    const maxDrag = maxKnobOffset * 1.45;
    if (dist > maxDrag) {
      const scale = (dist - maxDrag) / dist;
      const rect = stick.getBoundingClientRect();
      const centerX = rect.left + rect.width / 2;
      const centerY = rect.top + rect.height / 2;
      const maxShift = baseRadius * 0.24;
      originX = Math.max(centerX - maxShift, Math.min(centerX + maxShift, originX + dx * scale));
      originY = Math.max(centerY - maxShift, Math.min(centerY + maxShift, originY + dy * scale));
      dx = clientX - originX;
      dy = clientY - originY;
    }

    const clampedDist = Math.hypot(dx, dy);
    let visX = dx;
    let visY = dy;
    if (clampedDist > maxKnobOffset) {
      visX = (dx / clampedDist) * maxKnobOffset;
      visY = (dy / clampedDist) * maxKnobOffset;
    }

    const nextDir = classifyDirection(dx, dy);
    setDirection(nextDir);
    updateVisuals(visX, visY, nextDir);
  }

  stick.addEventListener('pointerdown', (event) => {
    if (!inGame || chatFocused || portraitQuery.matches || isModalOpen()) return;
    if (activePointerId !== null) return;
    if (event.button && event.button !== 0) return;

    event.preventDefault();
    event.stopPropagation();
    canvas.focus({ preventScroll: true });

    const rect = stick.getBoundingClientRect();
    baseRadius = rect.width / 2;
    maxKnobOffset = baseRadius * 0.60;
    const cx = rect.left + baseRadius;
    const cy = rect.top + baseRadius;
    const tapDist = Math.hypot(event.clientX - cx, event.clientY - cy);

    // Floating center inside inner 46% zone for smooth glide;
    // instant directional step when tapping outer directional ring!
    if (tapDist <= baseRadius * INNER_FLOAT_RATIO) {
      originX = event.clientX;
      originY = event.clientY;
    } else {
      originX = cx;
      originY = cy;
    }

    activePointerId = event.pointerId;
    try { stick.setPointerCapture(activePointerId); } catch (_) {}
    stick.classList.add('is-active');
    handleMove(event.clientX, event.clientY);
  }, { passive: false });

  stick.addEventListener('pointermove', (event) => {
    if (event.pointerId !== activePointerId) return;
    event.preventDefault();
    event.stopPropagation();
    handleMove(event.clientX, event.clientY);
  }, { passive: false });

  const onEnd = (event) => {
    if (event.pointerId !== activePointerId) return;
    event.preventDefault();
    event.stopPropagation();
    releaseAll();
  };

  stick.addEventListener('pointerup', onEnd, { passive: false });
  stick.addEventListener('pointercancel', onEnd, { passive: false });
  stick.addEventListener('lostpointercapture', (event) => {
    if (event.pointerId === activePointerId) releaseAll();
  });
  stick.addEventListener('contextmenu', (event) => event.preventDefault());

  // Safety cleanup hooks — guarantee ZERO stuck movement keys across all browser lifecycle transitions
  canvas.addEventListener('blur', releaseAll);
  window.addEventListener('blur', releaseAll);
  window.addEventListener('pagehide', releaseAll);
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) releaseAll();
  });
  document.addEventListener('fullscreenchange', releaseAll);
  portraitQuery.addEventListener('change', () => {
    if (portraitQuery.matches) releaseAll();
    syncInGameState();
  });

  // Disable movement while typing into virtual keyboard / chat
  if (vkb) {
    vkb.addEventListener('focus', () => { chatFocused = true; releaseAll(); });
    vkb.addEventListener('blur', () => { chatFocused = false; });
  }

  function syncInGameState() {
    const title = String(document.title || '');
    if (title.startsWith('ASTRA_MOBILE_CMD:')) return;
    const nowInGame = /Em jogo/i.test(title);
    inGame = nowInGame;
    if (inGame) {
      root.setAttribute('data-astra-in-game', '');
      const hideStick = portraitQuery.matches || isModalOpen();
      stick.hidden = hideStick;
      if (hideStick) releaseAll();
    } else {
      root.removeAttribute('data-astra-in-game');
      root.removeAttribute('data-astra-modal-open');
      stick.hidden = true;
      releaseAll();
    }
  }

  const titleEl = document.querySelector('title');
  if (titleEl && typeof MutationObserver === 'function') {
    new MutationObserver(syncInGameState).observe(titleEl, {
      childList: true,
      characterData: true,
      subtree: true
    });
  }
  setInterval(syncInGameState, 750);
  syncInGameState();

  window.AstraMobileJoystick = {
    release: releaseAll,
    sync: syncInGameState,
    getState: () => ({
      inGame,
      modalOpen: isModalOpen(),
      visible: !stick.hidden,
      activeDir,
      activePointerId,
      side: root.dataset.joystickSide || 'left'
    })
  };
})();
