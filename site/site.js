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

  // Play each screen recording only while it is on screen.
  // With reduced motion, show the controls and let the visitor start it.
  var clips = document.querySelectorAll(".js-clip");
  if (reduceMotion || !("IntersectionObserver" in window)) {
    clips.forEach(function (video) { video.controls = true; });
    return;
  }
  var player = new IntersectionObserver(function (entries) {
    entries.forEach(function (entry) {
      var video = entry.target;
      if (entry.isIntersecting) {
        video.preload = "auto";
        var playing = video.play();
        if (playing && playing.catch) {
          playing.catch(function () { video.controls = true; });
        }
      } else {
        video.pause();
      }
    });
  }, { threshold: 0.4 });
  clips.forEach(function (video) { player.observe(video); });
})();
