// Unit tests for script.js. They load the real index.html into jsdom, then run the real script against it,
// so a markup change that breaks a selector the script depends on fails here.
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

// Vitest runs from the project root.
const html = readFileSync(resolve(process.cwd(), 'index.html'), 'utf8');

// A controllable IntersectionObserver: tests call the recorded callbacks themselves.
class FakeObserver {
  static instances = [];
  constructor(callback, options) {
    this.callback = callback;
    this.options = options;
    this.observed = [];
    this.unobserved = [];
    this.disconnected = false;
    FakeObserver.instances.push(this);
  }
  observe(el) {
    this.observed.push(el);
  }
  unobserve(el) {
    this.unobserved.push(el);
  }
  disconnect() {
    this.disconnected = true;
  }
}

// opts.observer: install FakeObserver (default) or remove IntersectionObserver (false).
// opts.modal: give <dialog> showModal/close (default) or leave jsdom without them (false), to test the fallback.
async function load({ observer = true, modal = true, prepare } = {}) {
  document.documentElement.innerHTML = html; // kit-security-ok: loads the project's own index.html into jsdom
  if (prepare) prepare();
  FakeObserver.instances = [];
  if (observer) window.IntersectionObserver = FakeObserver;
  else delete window.IntersectionObserver;
  const dialog = window.HTMLDialogElement.prototype;
  if (modal) {
    dialog.showModal = vi.fn(function () {
      this.setAttribute('open', '');
    });
    dialog.close = vi.fn(function () {
      this.removeAttribute('open');
      this.dispatchEvent(new Event('close'));
    });
  } else {
    delete dialog.showModal;
    delete dialog.close;
  }
  vi.resetModules();
  await import('../script.js');
}

const $ = (selector) => document.querySelector(selector);
const $$ = (selector) => [...document.querySelectorAll(selector)];
const touch = (type, x, y) => {
  const event = new Event(type, { bubbles: true });
  const point = [{ clientX: x, clientY: y }];
  if (type === 'touchstart') event.touches = point;
  else event.changedTouches = point;
  return event;
};

beforeEach(() => {
  vi.spyOn(window, 'open').mockReturnValue(null);
});
afterEach(() => {
  vi.restoreAllMocks();
  document.body.style.overflow = '';
});

describe('page setup', () => {
  it('marks the page as JS-enabled and writes the current year', async () => {
    await load();
    expect(document.documentElement.classList.contains('js')).toBe(true);
    expect($('#year').textContent).toBe(String(new Date().getFullYear()));
  });
});

describe('mobile menu', () => {
  it('opens and closes from the toggle and keeps aria attributes in step', async () => {
    await load();
    const toggle = $('.nav-toggle');
    const links = $('#nav-links');
    expect(links.classList.contains('open')).toBe(false);

    toggle.click();
    expect(links.classList.contains('open')).toBe(true);
    expect(toggle.getAttribute('aria-expanded')).toBe('true');
    expect(toggle.getAttribute('aria-label')).toBe('Close menu');

    toggle.click();
    expect(links.classList.contains('open')).toBe(false);
    expect(toggle.getAttribute('aria-expanded')).toBe('false');
    expect(toggle.getAttribute('aria-label')).toBe('Open menu');
  });

  it('closes when a menu link is chosen', async () => {
    await load();
    $('.nav-toggle').click();
    $('#nav-links a').click();
    expect($('#nav-links').classList.contains('open')).toBe(false);
    expect($('.nav-toggle').getAttribute('aria-expanded')).toBe('false');
  });
});

describe('scroll reveals', () => {
  it('shows everything straight away when IntersectionObserver is unavailable', async () => {
    await load({ observer: false });
    expect($('.telemetry').classList.contains('in-view')).toBe(true);
    const reveal = $$('.reveal');
    expect(reveal.length).toBeGreaterThan(0);
    expect(reveal.every((el) => el.classList.contains('visible'))).toBe(true);
  });

  it('reveals the telemetry trace once, when it scrolls into view', async () => {
    await load();
    const telemetry = $('.telemetry');
    const observer = FakeObserver.instances.find((o) => o.observed.includes(telemetry) && o.options.threshold === 0.4);
    expect(observer).toBeDefined();

    observer.callback([{ isIntersecting: false, target: telemetry }], observer);
    expect(telemetry.classList.contains('in-view')).toBe(false);
    expect(observer.disconnected).toBe(false);

    observer.callback([{ isIntersecting: true, target: telemetry }], observer);
    expect(telemetry.classList.contains('in-view')).toBe(true);
    expect(observer.disconnected).toBe(true);
  });

  it('reveals each element once as it enters the viewport', async () => {
    await load();
    const observer = FakeObserver.instances.find((o) => o.options.threshold === 0.12);
    const [first, second] = observer.observed;

    observer.callback([{ isIntersecting: false, target: first }], observer);
    expect(first.classList.contains('visible')).toBe(false);

    observer.callback([{ isIntersecting: true, target: second }], observer);
    expect(second.classList.contains('visible')).toBe(true);
    expect(observer.unobserved).toContain(second);
    expect(first.classList.contains('visible')).toBe(false);
  });

  it('slides eyebrows and the about card in from the left', async () => {
    await load();
    expect($('.section .eyebrow').classList.contains('from-left')).toBe(true);
    const about = $('.about-card');
    expect(about.classList.contains('reveal')).toBe(true);
    expect(about.classList.contains('from-left')).toBe(true);
    // ...and nothing else does
    expect($('.card').classList.contains('from-left')).toBe(false);
    expect($('.section h2').classList.contains('from-left')).toBe(false);
  });

  it('starts revealing slightly before an element is fully in view', async () => {
    await load();
    const observer = FakeObserver.instances.find((o) => o.options.threshold === 0.12);
    expect(observer.options.rootMargin).toBe('0px 0px -40px 0px');
  });

  it('staggers siblings in a grid', async () => {
    await load();
    const cards = $$('.card');
    const grid = cards.filter((c) => c.parentElement === cards[0].parentElement);
    expect(grid.length).toBeGreaterThan(1);
    expect(grid[0].style.getPropertyValue('--d')).toBe('');
    expect(grid[1].style.getPropertyValue('--d')).toBe('0.09s');
  });
});

describe('reveal stagger cap', () => {
  it('stops adding delay after the fifth step', async () => {
    // Give the first card grid eight siblings so the cap (index 5) is actually reached.
    await load({
      prepare: () => {
        const first = document.querySelector('.card');
        while (first.parentElement.querySelectorAll('.card').length < 8) first.parentElement.appendChild(first.cloneNode(true));
      },
    });
    const grid = $$('.card').filter((c) => c.parentElement === $('.card').parentElement);
    expect(grid.length).toBe(8);
    const delay = (i) => grid[i].style.getPropertyValue('--d');
    expect(delay(4)).toBe(`${4 * 0.09}s`);
    expect(delay(5)).toBe(`${5 * 0.09}s`);
    expect(delay(6)).toBe(delay(5));
    expect(delay(7)).toBe(delay(5));
  });
});

describe('photo viewer', () => {
  const buttons = () => $$('.g-open');
  const photos = () => $$('.g-open img');

  it('opens on the photo that was tapped and shows its details', async () => {
    await load();
    buttons()[2].click();
    const lightbox = $('#lightbox');
    expect(lightbox.hasAttribute('open')).toBe(true);
    expect($('.lb-img').getAttribute('src')).toBe(photos()[2].currentSrc || photos()[2].src);
    expect($('.lb-img').alt).toBe(photos()[2].alt);
    expect($('.lb-count').textContent).toBe(`3 / ${photos().length}`);
    expect(document.body.style.overflow).toBe('hidden');
    expect(window.HTMLDialogElement.prototype.showModal).toHaveBeenCalledTimes(1);
  });

  it('steps with the buttons and wraps around at both ends', async () => {
    await load();
    const total = photos().length;
    buttons()[0].click();
    $('.lb-prev').click();
    expect($('.lb-count').textContent).toBe(`${total} / ${total}`);
    $('.lb-next').click();
    expect($('.lb-count').textContent).toBe(`1 / ${total}`);
    $('.lb-next').click();
    expect($('.lb-count').textContent).toBe(`2 / ${total}`);
  });

  it('steps with the arrow keys and ignores other keys', async () => {
    await load();
    const total = photos().length;
    buttons()[0].click();
    const press = (key) => $('#lightbox').dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }));
    press('ArrowRight');
    expect($('.lb-count').textContent).toBe(`2 / ${total}`);
    press('ArrowLeft');
    press('ArrowLeft');
    expect($('.lb-count').textContent).toBe(`${total} / ${total}`);
    press('Enter');
    expect($('.lb-count').textContent).toBe(`${total} / ${total}`);
  });

  it('closes from the close button and restores page scrolling', async () => {
    await load();
    buttons()[0].click();
    $('.lb-close').click();
    expect($('#lightbox').hasAttribute('open')).toBe(false);
    expect(document.body.style.overflow).toBe('');
  });

  it('closes when the dark area around the photo is clicked, but not when the photo is', async () => {
    await load();
    buttons()[0].click();
    $('.lb-img').click();
    expect($('#lightbox').hasAttribute('open')).toBe(true);
    $('.lb-figure').click();
    expect($('#lightbox').hasAttribute('open')).toBe(false);

    buttons()[0].click();
    $('#lightbox').click();
    expect($('#lightbox').hasAttribute('open')).toBe(false);
  });

  it('still opens and closes in a browser without <dialog> methods', async () => {
    await load({ modal: false });
    buttons()[1].click();
    expect($('#lightbox').hasAttribute('open')).toBe(true);
    expect($('#lightbox').getAttribute('open')).toBe('');
    $('.lb-close').click();
    expect($('#lightbox').hasAttribute('open')).toBe(false);
  });

  describe('swipe', () => {
    const swipe = (fromX, fromY, toX, toY) => {
      $('#lightbox').dispatchEvent(touch('touchstart', fromX, fromY));
      $('#lightbox').dispatchEvent(touch('touchend', toX, toY));
    };

    it('goes to the next photo on a left swipe and the previous on a right swipe', async () => {
      await load();
      const total = photos().length;
      buttons()[0].click();
      swipe(200, 100, 100, 105);
      expect($('.lb-count').textContent).toBe(`2 / ${total}`);
      swipe(100, 100, 200, 95);
      expect($('.lb-count').textContent).toBe(`1 / ${total}`);
    });

    it('closes on a long downward swipe', async () => {
      await load();
      buttons()[0].click();
      swipe(100, 100, 105, 250);
      expect($('#lightbox').hasAttribute('open')).toBe(false);
    });

    it('ignores a short sideways movement', async () => {
      await load();
      const total = photos().length;
      buttons()[0].click();
      swipe(100, 100, 130, 100);
      expect($('.lb-count').textContent).toBe(`1 / ${total}`);
      expect($('#lightbox').hasAttribute('open')).toBe(true);
    });

    it('a mostly-vertical drag closes the viewer instead of changing photo', async () => {
      await load();
      buttons()[0].click();
      swipe(100, 100, 160, 400);
      expect($('#lightbox').hasAttribute('open')).toBe(false);
    });

    it('ignores a touch end that has no matching touch start', async () => {
      await load();
      const total = photos().length;
      buttons()[0].click();
      // Large enough to count as a swipe if it were measured from nothing.
      $('#lightbox').dispatchEvent(touch('touchend', 200, 200));
      expect($('.lb-count').textContent).toBe(`1 / ${total}`);
      expect($('#lightbox').hasAttribute('open')).toBe(true);
    });

    it('needs more than 50px sideways, and more sideways than down, to change photo', async () => {
      await load();
      const total = photos().length;
      buttons()[0].click();
      swipe(100, 100, 150, 100); // exactly 50px: not enough
      expect($('.lb-count').textContent).toBe(`1 / ${total}`);
      swipe(100, 100, 160, 160); // equal sideways and down: not a sideways swipe
      expect($('.lb-count').textContent).toBe(`1 / ${total}`);
      swipe(151, 100, 100, 100); // 51px to the left: enough, goes to the next photo
      expect($('.lb-count').textContent).toBe(`2 / ${total}`);
    });

    it('needs more than 90px down, and more down than sideways, to close', async () => {
      await load();
      buttons()[0].click();
      swipe(100, 100, 100, 190); // exactly 90px: not enough
      expect($('#lightbox').hasAttribute('open')).toBe(true);
      swipe(100, 100, 100, 120); // a small downward move
      expect($('#lightbox').hasAttribute('open')).toBe(true);
      swipe(100, 100, 200, 200); // 100px both ways: not mostly downward
      expect($('#lightbox').hasAttribute('open')).toBe(true);
      swipe(100, 100, 100, 191); // 91px straight down: closes
      expect($('#lightbox').hasAttribute('open')).toBe(false);
    });

    it('listens for touch starts passively so scrolling is not held up', async () => {
      const spy = vi.spyOn(window.EventTarget.prototype, 'addEventListener');
      await load();
      const calls = spy.mock.calls.filter(([type]) => type === 'touchstart' || type === 'scroll');
      expect(calls.length).toBeGreaterThanOrEqual(2);
      for (const call of calls) expect(call[2]).toEqual({ passive: true });
    });
  });
});

describe('photo strip', () => {
  // jsdom does no layout, so give the strip fixed geometry: ten 100px photos in a 300px window.
  function layout({ scrollLeft = 0, count = 10, width = 100, view = 300, total = count * width } = {}) {
    const strip = $('.g-strip');
    const kids = [...strip.children].slice(0, count);
    const state = { scrollLeft };
    Object.defineProperty(strip, 'scrollWidth', { configurable: true, value: total });
    Object.defineProperty(strip, 'clientWidth', { configurable: true, value: view });
    Object.defineProperty(strip, 'scrollLeft', {
      configurable: true,
      get: () => state.scrollLeft,
      set: (v) => {
        state.scrollLeft = v;
      },
    });
    // The strip sits 50px from the window's left edge, so positions must be measured relative to it.
    const edge = 50;
    strip.getBoundingClientRect = () => ({ left: edge, right: edge + view });
    kids.forEach((kid, i) => {
      kid.getBoundingClientRect = () => ({
        left: edge + i * width - state.scrollLeft,
        right: edge + (i + 1) * width - state.scrollLeft,
      });
    });
    Object.defineProperty(strip, 'children', { configurable: true, value: kids });
    strip.scrollTo = vi.fn();
    // Let the script re-read the geometry, as a real scroll would (it starts disabled: jsdom has no layout).
    strip.dispatchEvent(new Event('scroll'));
    return { strip, state };
  }
  const [LEFT, RIGHT] = [0, 1];
  const btn = (i) => $$('.g-strip-btn')[i];

  it('disables the left arrow at the start and marks the row as not scrolled', async () => {
    await load();
    const { strip } = layout();
    strip.dispatchEvent(new Event('scroll'));
    expect(btn(LEFT).disabled).toBe(true);
    expect(btn(RIGHT).disabled).toBe(false);
    expect(strip.classList.contains('mid')).toBe(false);
    expect(strip.classList.contains('at-end')).toBe(false);
  });

  it('enables both arrows in the middle', async () => {
    await load();
    const { strip, state } = layout();
    state.scrollLeft = 200;
    strip.dispatchEvent(new Event('scroll'));
    expect(btn(LEFT).disabled).toBe(false);
    expect(btn(RIGHT).disabled).toBe(false);
    expect(strip.classList.contains('mid')).toBe(true);
    expect(strip.classList.contains('at-end')).toBe(false);
  });

  it('starts with both arrows off until the strip has room to scroll', async () => {
    await load();
    expect(btn(LEFT).disabled).toBe(true);
    expect(btn(RIGHT).disabled).toBe(true);
  });

  it('treats 2px from either end as the end, and a short row as not scrolled', async () => {
    await load();
    const { strip, state } = layout({ total: 1000 });
    state.scrollLeft = 2;
    strip.dispatchEvent(new Event('scroll'));
    expect(btn(LEFT).disabled).toBe(true);
    state.scrollLeft = 3;
    strip.dispatchEvent(new Event('scroll'));
    expect(btn(LEFT).disabled).toBe(false);
    state.scrollLeft = 698; // scrollWidth - clientWidth - 2
    strip.dispatchEvent(new Event('scroll'));
    expect(btn(RIGHT).disabled).toBe(true);
    state.scrollLeft = 697;
    strip.dispatchEvent(new Event('scroll'));
    expect(btn(RIGHT).disabled).toBe(false);

    // A row that already fits has nowhere to scroll: no end fade.
    const short = layout({ count: 2, view: 300 });
    short.strip.dispatchEvent(new Event('scroll'));
    expect(short.strip.classList.contains('at-end')).toBe(false);
  });

  it('disables the right arrow at the end', async () => {
    await load();
    const { strip, state } = layout();
    state.scrollLeft = 700;
    strip.dispatchEvent(new Event('scroll'));
    expect(btn(RIGHT).disabled).toBe(true);
    expect(btn(LEFT).disabled).toBe(false);
    expect(strip.classList.contains('at-end')).toBe(true);
    expect(strip.classList.contains('mid')).toBe(false);
  });

  it('updates on window resize and on load', async () => {
    await load();
    const { strip, state } = layout();
    state.scrollLeft = 200;
    window.dispatchEvent(new Event('resize'));
    expect(strip.classList.contains('mid')).toBe(true);
    state.scrollLeft = 0;
    window.dispatchEvent(new Event('load'));
    expect(strip.classList.contains('mid')).toBe(false);
  });

  it('scrolls right to the left edge of the first photo that is cut off', async () => {
    await load();
    const { strip } = layout();
    btn(RIGHT).click();
    expect(strip.scrollTo).toHaveBeenCalledWith({ left: 300, behavior: 'smooth' });
  });

  it('scrolls right to the very end when no photo is cut off', async () => {
    await load();
    // Three photos fit in the window, but the row has 4px of padding, so it is not quite at the end.
    const { strip } = layout({ count: 3, view: 300, total: 304 });
    btn(RIGHT).click();
    expect(strip.scrollTo).toHaveBeenCalledWith({ left: 304, behavior: 'smooth' });
  });

  it('scrolls left by one window, landing on a photo edge', async () => {
    await load();
    const { strip } = layout({ scrollLeft: 450 });
    btn(LEFT).click();
    expect(strip.scrollTo).toHaveBeenCalledWith({ left: 200, behavior: 'smooth' });
  });

  it('measures photo edges from the row, not the window, when scrolling right', async () => {
    await load();
    const { strip } = layout({ scrollLeft: 100 });
    btn(RIGHT).click();
    expect(strip.scrollTo).toHaveBeenCalledWith({ left: 400, behavior: 'smooth' });
  });

  it('treats a photo whose edge is within 1px of the window end as fully shown', async () => {
    await load();
    // Photos are 101px wide; scrolled 2px, the window ends at 302, so the third photo ends at 303 (1px past).
    const { strip } = layout({ scrollLeft: 2, width: 101 });
    btn(RIGHT).click();
    expect(strip.scrollTo).toHaveBeenCalledWith({ left: 303, behavior: 'smooth' });
  });

  it('lands on a photo that starts exactly 1px before the target when scrolling left', async () => {
    await load();
    // Photos are 75px wide; scrolled 451px with a 300px window, the target is 151, and the photo starting at 150 qualifies.
    const { strip } = layout({ scrollLeft: 451, width: 75 });
    btn(LEFT).click();
    expect(strip.scrollTo).toHaveBeenCalledWith({ left: 150, behavior: 'smooth' });
  });

  it('goes back to the start when no photo starts at or after the target', async () => {
    await load();
    const { strip } = layout({ scrollLeft: 1300 });
    btn(LEFT).click();
    expect(strip.scrollTo).toHaveBeenCalledWith({ left: 0, behavior: 'smooth' });
  });

  it('scrolls left to the start when near it', async () => {
    await load();
    const { strip } = layout({ scrollLeft: 100 });
    btn(LEFT).click();
    expect(strip.scrollTo).toHaveBeenCalledWith({ left: 0, behavior: 'smooth' });
  });
});

describe('booking form', () => {
  const fill = ({ name = '', service, message = '' } = {}) => {
    const form = $('#contact-form');
    form.elements.name.value = name;
    if (service) form.elements.service.value = service;
    form.elements.message.value = message;
    return form;
  };
  const submit = (form) => form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));

  it('asks for a name and does not open WhatsApp when it is missing', async () => {
    await load();
    const form = fill({ name: '   ' });
    $('.form-status').textContent = 'old message';
    const focus = vi.spyOn(form.elements.name, 'focus');
    const event = new Event('submit', { bubbles: true, cancelable: true });
    form.dispatchEvent(event);

    expect(event.defaultPrevented).toBe(true);
    expect(window.open).not.toHaveBeenCalled();
    expect($('#name-error').textContent).toBe('Please enter your name.');
    expect(form.elements.name.getAttribute('aria-invalid')).toBe('true');
    expect(form.elements.name.getAttribute('aria-describedby')).toBe('name-error');
    expect($('.form-status').textContent).toBe('');
    expect(focus).toHaveBeenCalled();
  });

  it('does not stack error messages on repeated empty submits', async () => {
    await load();
    const form = fill();
    submit(form);
    submit(form);
    expect($$('#name-error').length).toBe(1);
  });

  it('opens WhatsApp with the name, service and note, and offers a fallback link', async () => {
    await load();
    const form = fill({ name: '  Sam  ', service: 'Data Analysis', message: ' Karting since 2019 ' });
    submit(form);

    expect(window.open).toHaveBeenCalledTimes(1);
    const [url, target, features] = window.open.mock.calls[0];
    expect(url).toMatch(/^https:\/\/wa\.me\/\d{8,15}\?text=/);
    expect(target).toBe('_blank');
    expect(features).toBe('noopener');
    const text = decodeURIComponent(url.split('?text=')[1]);
    expect(text).toBe("Hi Ethan, my name is Sam. I'm interested in Data Analysis.\n\nKarting since 2019");

    const link = $('.form-status a');
    expect(link.getAttribute('href')).toBe(url);
    expect(link.getAttribute('rel')).toBe('noopener');
    expect($('.form-status').textContent).toContain('WhatsApp is opening');
  });

  it('leaves out the note section when no note is given', async () => {
    await load();
    submit(fill({ name: 'Alex', service: 'Driver Coaching' }));
    const text = decodeURIComponent(window.open.mock.calls[0][0].split('?text=')[1]);
    expect(text).toBe("Hi Ethan, my name is Alex. I'm interested in Driver Coaching.");
  });

  it('clears an earlier error once a name is entered', async () => {
    await load();
    const form = fill();
    submit(form);
    expect($('#name-error')).not.toBeNull();

    form.elements.name.value = 'Sam';
    submit(form);
    expect($('#name-error')).toBeNull();
    expect(form.elements.name.hasAttribute('aria-invalid')).toBe(false);
    expect(form.elements.name.hasAttribute('aria-describedby')).toBe(false);
    expect(window.open).toHaveBeenCalledTimes(1);
  });

  it('encodes special characters so the message cannot break the link', async () => {
    await load();
    submit(fill({ name: 'A&B #1', service: 'Driver Coaching', message: 'x=1&y=2' }));
    const url = window.open.mock.calls[0][0];
    expect(url.split('?text=')[1]).not.toMatch(/[&# ]/);
  });
});
