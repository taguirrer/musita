// The example on the front page: hold the pill (or the right Command key, as in the app) and a
// written phrase is "dictated". It never opens the microphone: what is heard is in the page.
(() => {
  const place = document.querySelector(".try");
  const phrases = JSON.parse(place.querySelector("script").textContent);
  const [written, heard, live, hold, hint] = [".written", ".heard", ".live", ".hold", ".hint"].map((s) => place.querySelector(s));
  const bars = [...hold.querySelectorAll("i")], rest = bars.map((bar) => bar.getAttribute("style")), restHint = hint.innerHTML;
  const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
  let next = 0, ticks = 0, timer = null;

  function start() {
    if (timer) return;
    document.body.classList.add("listening");
    hint.textContent = hint.dataset.listening;
    written.textContent = heard.textContent = "";
    const words = phrases[next].said.split(" ");
    ticks = 0;
    timer = setInterval(() => {
      ticks += 1;
      const said = Math.min(words.length, Math.floor(ticks / 2.4));
      live.textContent = words.slice(Math.max(0, said - 5), said).join(" ");
      if (still) return;
      const speaking = said < words.length;
      bars.forEach((bar) => bar.setAttribute("style", `--h:${speaking ? 6 + Math.random() * 24 : 5}`));
    }, 100);
  }

  function stop() {
    if (!timer) return;
    clearInterval(timer);
    timer = null;
    document.body.classList.remove("listening");
    bars.forEach((bar, i) => bar.setAttribute("style", rest[i]));
    live.textContent = "";
    hint.innerHTML = restHint;
    // Let go at once and there is nothing to write, as in the app.
    if (ticks < 3) return;
    const phrase = phrases[next];
    written.textContent = phrase.written;
    heard.textContent = `${heard.dataset.label} “${phrase.said}”`;
    next = (next + 1) % phrases.length;
  }

  hold.addEventListener("pointerdown", (event) => { if (event.button === 0) { hold.setPointerCapture(event.pointerId); start(); } });
  for (const end of ["pointerup", "pointercancel", "lostpointercapture"]) hold.addEventListener(end, stop);
  hold.addEventListener("contextmenu", (event) => event.preventDefault());
  hold.addEventListener("keydown", (event) => { if (event.code === "Space" || event.code === "Enter") { event.preventDefault(); start(); } });
  hold.addEventListener("keyup", (event) => { if (event.code === "Space" || event.code === "Enter") { event.preventDefault(); stop(); } });
  addEventListener("keydown", (event) => { event.code === "MetaRight" ? start() : event.metaKey && stop(); });
  addEventListener("keyup", (event) => { if (event.code === "MetaRight") stop(); });
  addEventListener("blur", stop);

  const copy = document.querySelector(".brew button");
  copy.addEventListener("click", async () => {
    await navigator.clipboard.writeText(document.querySelector(".brew code").textContent);
    copy.textContent = copy.dataset.done;
  });
})();
