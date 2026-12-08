import { gsap } from "gsap";
import { ScrollTrigger } from "gsap/ScrollTrigger";
import { createArtwork, type Artwork } from "./artwork";

gsap.registerPlugin(ScrollTrigger);

const find = <T extends HTMLElement>(selector: string) => document.querySelector<T>(selector)!;
const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

const artButton = find<HTMLButtonElement>("#art");
let artwork: Artwork | null = null;
try {
  artwork = createArtwork(find<HTMLCanvasElement>("#art canvas"));
  gsap.ticker.add(artwork.render);
} catch {
  artButton.classList.add("no-webgl");
  artButton.disabled = true;
}

playIntro();
trackSections();
keepOpenedProjectInView();
setUpIndex();
setUpGrid();
if (artwork) setUpArtwork(artwork);

function playIntro() {
  const letters = gsap.utils.toArray<HTMLElement>(".title-part > span");
  document.documentElement.classList.remove("intro-pending");

  if (reducedMotion) {
    if (artwork) {
      artwork.state.reveal = 1;
      artwork.invalidate();
    }
    return;
  }

  const timeline = gsap.timeline({ defaults: { ease: "expo.out" } });
  timeline
    .fromTo(letters, { yPercent: 110 }, { yPercent: 0, duration: 1.1, stagger: 0.07 })
    .fromTo(".lower", { "--rule-scale": 0 }, { "--rule-scale": 1, duration: 1.2 }, 0.2);
  if (artwork) {
    timeline.to(
      artwork.state,
      { reveal: 1, duration: 1.8, ease: "power2.inOut", onUpdate: artwork.invalidate },
      0.1,
    );
  }
}

/** Keeps the section name in the header in step with the scroll position. */
function trackSections() {
  const label = find("#current-section");
  gsap.utils.toArray<HTMLElement>("[data-section]").forEach((section) => {
    ScrollTrigger.create({
      trigger: section,
      start: "top center",
      end: "bottom center",
      onToggle: ({ isActive }) => {
        if (isActive) label.textContent = section.dataset.section!;
      },
    });
  });

  // Opening a project moves everything below it, so measure the sections again.
  const remeasure = gsap.delayedCall(0.2, () => ScrollTrigger.refresh()).pause();
  new ResizeObserver(() => remeasure.restart(true)).observe(find("#work"));
}

/**
 * Opening a project closes the one that was open. When that one is further up, everything below
 * it slides up, so stop the clicked heading from sliding under the header.
 */
function keepOpenedProjectInView() {
  const header = find(".bar");
  find("#work").addEventListener("click", (event) => {
    const summary = (event.target as HTMLElement).closest("summary");
    if (!summary) return;
    const hold = () => {
      const hidden = summary.getBoundingClientRect().top - header.offsetHeight;
      if (hidden < 0) window.scrollBy({ top: hidden, behavior: "instant" });
    };
    gsap.to({}, { duration: 0.5, onUpdate: hold }); // Slightly longer than the CSS transition.
  });
}

function setUpIndex() {
  const panel = find("#index-panel");
  panel.addEventListener("click", (event) => {
    if ((event.target as HTMLElement).closest("a")) panel.hidePopover();
  });
}

function setUpGrid() {
  const toggle = find("#grid-toggle");
  const overlay = find("#grid-overlay");
  toggle.addEventListener("click", () => {
    const show = overlay.hidden;
    overlay.hidden = !show;
    toggle.setAttribute("aria-pressed", String(show));
    if (show && !reducedMotion) {
      gsap.fromTo(
        overlay.children,
        { scaleY: 0 },
        { scaleY: 1, duration: 0.6, ease: "expo.out", stagger: 0.02, overwrite: true },
      );
    }
  });
}

function setUpArtwork({ state, invalidate, nextShape }: Artwork) {
  if (reducedMotion) {
    artButton.addEventListener("click", nextShape);
    return;
  }

  let changing = false;
  artButton.addEventListener("click", () => {
    if (changing) return;
    changing = true;
    gsap
      .timeline({ onUpdate: invalidate, onComplete: () => void (changing = false) })
      .to(state, { scale: 0, duration: 0.35, ease: "power3.in" })
      .call(nextShape)
      .to(state, { scale: 1, duration: 0.8, ease: "expo.out" });
  });

  // The solid leans toward the pointer and the light follows it.
  const follow = { duration: 0.9, ease: "power3.out", onUpdate: invalidate };
  const moveX = gsap.quickTo(state, "x", follow);
  const moveY = gsap.quickTo(state, "y", follow);
  const turnX = gsap.quickTo(state, "turnX", follow);
  const turnY = gsap.quickTo(state, "turnY", follow);
  window.addEventListener("pointermove", (event) => {
    if (event.pointerType === "touch") return;
    const box = artButton.getBoundingClientRect();
    const clamp = gsap.utils.clamp(-1, 1);
    const x = clamp((event.clientX - box.left - box.width / 2) / (box.width / 2));
    const y = clamp(-(event.clientY - box.top - box.height / 2) / (box.height / 2));
    moveX(x);
    moveY(y);
    turnX(x);
    turnY(y);
  });

  // Scrolling away from the intro sets the solid like a sun.
  gsap.to(state, {
    sink: 1,
    ease: "none",
    onUpdate: invalidate,
    scrollTrigger: { trigger: "#intro", start: "top top+=44", end: "bottom top", scrub: 0.4 },
  });
}
