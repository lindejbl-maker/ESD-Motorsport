document.documentElement.classList.add('js');

// Mobile menu
const toggle = document.querySelector('.nav-toggle');
const links = document.getElementById('nav-links');
function setMenu(open) {
  links.classList.toggle('open', open);
  toggle.setAttribute('aria-expanded', String(open));
  toggle.setAttribute('aria-label', open ? 'Close menu' : 'Open menu');
}
toggle.addEventListener('click', () => setMenu(!links.classList.contains('open')));
links.querySelectorAll('a').forEach((a) => a.addEventListener('click', () => setMenu(false)));

const hasIO = 'IntersectionObserver' in window;

// Draw the telemetry trace when it scrolls into view
const telemetry = document.querySelector('.telemetry');
if (hasIO) {
  new IntersectionObserver(
    (entries, obs) => {
      entries.forEach((e) => {
        if (e.isIntersecting) {
          e.target.classList.add('in-view');
          obs.disconnect();
        }
      });
    },
    { threshold: 0.4 },
  ).observe(telemetry);
} else {
  telemetry.classList.add('in-view');
}

// Slide sections in as they scroll into view
const revealGroups = [
  '.section .eyebrow',
  '.section h2',
  '.section-lead',
  '#about p:not(.eyebrow):not(.section-lead)',
  '.card',
  '.checks li',
  '.telemetry',
  '.gallery figure',
  '.g-strip-wrap',
  '.steps li',
  '.contact-form',
  '.stats-grid > div',
];
const revealEls = document.querySelectorAll(revealGroups.join(','));
revealEls.forEach((el) => {
  el.classList.add('reveal');
  if (el.matches('.about-card, .eyebrow')) el.classList.add('from-left');
  // stagger siblings in grids/lists
  const sibs = el.parentElement ? [...el.parentElement.children].filter((c) => c.matches(revealGroups.join(','))) : [];
  const i = sibs.indexOf(el);
  if (i > 0 && el.matches('.card, .checks li, .gallery figure, .steps li, .stats-grid > div')) {
    el.style.setProperty('--d', `${Math.min(i, 5) * 0.09}s`);
  }
});
document.querySelector('.about-card')?.classList.add('reveal', 'from-left');
if (hasIO) {
  const io = new IntersectionObserver(
    (entries) => {
      entries.forEach((e) => {
        if (e.isIntersecting) {
          e.target.classList.add('visible');
          io.unobserve(e.target);
        }
      });
    },
    { threshold: 0.12, rootMargin: '0px 0px -40px 0px' },
  );
  document.querySelectorAll('.reveal').forEach((el) => io.observe(el));
} else {
  document.querySelectorAll('.reveal').forEach((el) => el.classList.add('visible'));
}

// Full-screen photo viewer (tap, arrows, keyboard, swipe)
const lightbox = document.getElementById('lightbox');
const lbImg = lightbox.querySelector('.lb-img');
const lbCount = lightbox.querySelector('.lb-count');
const photos = [...document.querySelectorAll('.g-open img')];
let current = 0;

function show(i) {
  current = (i + photos.length) % photos.length;
  const p = photos[current];
  lbImg.src = p.currentSrc || p.src;
  lbImg.alt = p.alt;
  lbCount.textContent = `${current + 1} / ${photos.length}`;
}
function openViewer(i) {
  show(i);
  if (typeof lightbox.showModal === 'function') lightbox.showModal();
  else lightbox.setAttribute('open', '');
  document.body.style.overflow = 'hidden';
}
function closeViewer() {
  if (typeof lightbox.close === 'function') lightbox.close();
  else lightbox.removeAttribute('open');
}
lightbox.addEventListener('close', () => {
  document.body.style.overflow = '';
});

document.querySelectorAll('.g-open').forEach((btn, i) => btn.addEventListener('click', () => openViewer(i)));
lightbox.querySelector('.lb-prev').addEventListener('click', () => show(current - 1));
lightbox.querySelector('.lb-next').addEventListener('click', () => show(current + 1));
lightbox.querySelector('.lb-close').addEventListener('click', closeViewer);
// click on the dark area (not the photo or buttons) closes it
lightbox.addEventListener('click', (e) => {
  if (e.target === lightbox || e.target.classList.contains('lb-figure')) closeViewer();
});
lightbox.addEventListener('keydown', (e) => {
  if (e.key === 'ArrowLeft') show(current - 1);
  if (e.key === 'ArrowRight') show(current + 1);
});
let touchX = null,
  touchY = null;
lightbox.addEventListener(
  'touchstart',
  (e) => {
    touchX = e.touches[0].clientX;
    touchY = e.touches[0].clientY;
  },
  { passive: true },
);
lightbox.addEventListener('touchend', (e) => {
  if (touchX === null) return;
  const dx = e.changedTouches[0].clientX - touchX;
  const dy = e.changedTouches[0].clientY - touchY;
  if (Math.abs(dx) > 50 && Math.abs(dx) > Math.abs(dy)) show(current + (dx < 0 ? 1 : -1));
  else if (dy > 90 && Math.abs(dy) > Math.abs(dx)) closeViewer(); // swipe down to close
  touchX = touchY = null;
});

// "More from the track" strip: arrow buttons scroll it, and switch off at each end
const strip = document.querySelector('.g-strip');
const stripBtns = document.querySelectorAll('.g-strip-btn');
function updateStripBtns() {
  const max = strip.scrollWidth - strip.clientWidth - 2;
  const atStart = strip.scrollLeft <= 2,
    atEnd = strip.scrollLeft >= max;
  stripBtns[0].disabled = atStart;
  stripBtns[1].disabled = atEnd;
  strip.classList.toggle('mid', !atStart && !atEnd);
  strip.classList.toggle('at-end', atEnd && !atStart);
}
// Jump to the edge of a photo, so the row never stops on a half-shown photo
function stripTarget(dir) {
  const box = strip.getBoundingClientRect();
  const starts = [...strip.children].map((f) => f.getBoundingClientRect().left - box.left + strip.scrollLeft);
  const ends = [...strip.children].map((f) => f.getBoundingClientRect().right - box.left + strip.scrollLeft);
  const viewEnd = strip.scrollLeft + strip.clientWidth;
  if (dir > 0) {
    const i = ends.findIndex((e) => e > viewEnd + 1); // first photo that is cut off on the right
    return i === -1 ? strip.scrollWidth : starts[i];
  }
  const goal = strip.scrollLeft - strip.clientWidth;
  const i = starts.findIndex((x) => x >= goal - 1);
  return i <= 0 ? 0 : starts[i];
}
stripBtns.forEach((b) =>
  b.addEventListener('click', () => strip.scrollTo({ left: stripTarget(Number(b.dataset.dir)), behavior: 'smooth' })),
);
strip.addEventListener('scroll', updateStripBtns, { passive: true });
window.addEventListener('resize', updateStripBtns);
updateStripBtns();
window.addEventListener('load', updateStripBtns);

// Booking form: builds a WhatsApp message from the form and opens WhatsApp to send it to Ethan
const WHATSAPP_NUMBER = '27817944322';
const form = document.getElementById('contact-form');
const status = form.querySelector('.form-status');
function setError(input, msg) {
  const field = input.closest('.field');
  let err = field.querySelector('.error');
  if (msg) {
    if (!err) {
      err = document.createElement('span');
      err.className = 'error';
      err.id = input.id + '-error';
      field.appendChild(err);
    }
    err.textContent = msg;
    input.setAttribute('aria-invalid', 'true');
    input.setAttribute('aria-describedby', err.id);
  } else if (err) {
    err.remove();
    input.removeAttribute('aria-invalid');
    input.removeAttribute('aria-describedby');
  }
}
form.addEventListener('submit', (e) => {
  e.preventDefault();
  const name = form.elements.name;
  if (!name.value.trim()) {
    setError(name, 'Please enter your name.');
    status.textContent = '';
    name.focus();
    return;
  }
  setError(name);
  const service = form.elements.service.value;
  const note = form.elements.message.value.trim();
  const text = `Hi Ethan, my name is ${name.value.trim()}. I'm interested in ${service}.` + (note ? `\n\n${note}` : '');
  const url = `https://wa.me/${WHATSAPP_NUMBER}?text=${encodeURIComponent(text)}`;
  window.open(url, '_blank', 'noopener');
  status.innerHTML = `WhatsApp is opening with your message — just tap send. Didn't open? <a href="${url}" target="_blank" rel="noopener">Open WhatsApp</a>.`;
});

document.getElementById('year').textContent = new Date().getFullYear();
