// Intro site behaviour: coming-soon message, scroll reveal and clip playback.
(function () {
  "use strict";

  var reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  // The App Store buttons show a short "coming soon" toast.
  var toast = document.querySelector(".toast");
  var toastTimer;
  document.querySelectorAll(".js-soon").forEach(function (button) {
    button.addEventListener("click", function () {
      if (!toast) return;
      // "|" marks where the message may break onto a second line on phones.
      toast.textContent = "";
      toast.getAttribute("data-text").split("|").forEach(function (part) {
        var span = document.createElement("span");
        span.textContent = part;
        toast.appendChild(span);
      });
      toast.classList.add("show");
      clearTimeout(toastTimer);
      toastTimer = setTimeout(function () { toast.classList.remove("show"); }, 3500);
    });
  });

  // Fade sections in as they scroll into view.
  var reveals = document.querySelectorAll(".reveal");
  if (!("IntersectionObserver" in window)) {
    reveals.forEach(function (el) { el.classList.add("in"); });
  } else {
    var revealer = new IntersectionObserver(function (entries) {
      entries.forEach(function (entry) {
        if (entry.isIntersecting) {
          entry.target.classList.add("in");
          revealer.unobserve(entry.target);
        }
      });
    }, { rootMargin: "0px 0px -6% 0px" });
    reveals.forEach(function (el) { revealer.observe(el); });
    // At the bottom of the page, show anything still waiting.
    window.addEventListener("scroll", function () {
      var root = document.documentElement;
      if (window.innerHeight + window.scrollY >= root.scrollHeight - 4) {
        reveals.forEach(function (el) { el.classList.add("in"); });
      }
    }, { passive: true });
  }

  // Screen recordings behave like silent animations: no controls, they play
  // while on screen and pause when scrolled away. A tap pauses or resumes one.
  // Browsers that refuse to autoplay (for example iOS Low Power Mode) start
  // the visible clips on the visitor's first tap. With reduced motion the
  // clips wait for a tap instead of starting on their own.
  var clips = [].slice.call(document.querySelectorAll(".js-clip"));
  var onScreen = new Set();
  var pausedByVisitor = new Set();

  function start(video) {
    video.preload = "auto";
    var playing = video.play();
    if (playing && playing.catch) playing.catch(function () { waitForTap(); });
  }

  var waiting = false;
  var resumedAt = 0;
  function waitForTap() {
    if (waiting) return;
    waiting = true;
    var resume = function () {
      waiting = false;
      resumedAt = Date.now();
      document.removeEventListener("touchend", resume, true);
      document.removeEventListener("click", resume, true);
      onScreen.forEach(function (video) {
        if (!pausedByVisitor.has(video)) start(video);
      });
    };
    document.addEventListener("touchend", resume, true);
    document.addEventListener("click", resume, true);
  }

  clips.forEach(function (video) {
    video.controls = false;
    if (reduceMotion) pausedByVisitor.add(video);
    video.addEventListener("click", function () {
      // The tap that just unblocked playback should not also pause the clip.
      if (Date.now() - resumedAt < 800) return;
      if (video.paused) {
        pausedByVisitor.delete(video);
        start(video);
      } else {
        pausedByVisitor.add(video);
        video.pause();
      }
    });
  });

  if (!("IntersectionObserver" in window)) {
    if (!reduceMotion) clips.forEach(start);
    return;
  }
  var player = new IntersectionObserver(function (entries) {
    entries.forEach(function (entry) {
      var video = entry.target;
      if (entry.isIntersecting) {
        onScreen.add(video);
        if (!pausedByVisitor.has(video)) start(video);
      } else {
        onScreen.delete(video);
        video.pause();
      }
    });
  }, { threshold: 0.4 });
  clips.forEach(function (video) { player.observe(video); });
})();
