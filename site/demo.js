// The drawing of a Mac and a phone: each button sends something along the line.
const tries = {
  file: { to: "phone", mac: ["Sent", "holiday.jpg"], phone: ["Saved", "holiday.jpg"], says: "Drop a file on the menu bar icon, and it's on your phone." },
  text: { to: "phone", mac: ["You", "On my way!"], phone: ["Ann", "Where are you?"], says: "Read and answer texts in their own window on the Mac." },
  copy: { to: "mac", mac: ["Pasted", "48 Station Road"], phone: ["Copied", "48 Station Road"], says: "Share the clipboard from your phone, and paste on the Mac." },
  ring: { to: "phone", mac: ["Ringing", "your phone"], phone: ["Here!", ""], says: "Make the phone ring from the Mac. It works the other way round, too." },
  call: { to: "mac", mac: ["Ann is calling", "Sound is muted"], phone: ["Ann", "is calling"], says: "See who's calling. If you like, the Mac goes quiet by itself." },
}
const demo = document.getElementById("demo"), parcel = demo.querySelector(".parcel"), says = demo.querySelector(".says")
const buttons = [...demo.querySelectorAll("button")]
const still = matchMedia("(prefers-reduced-motion: reduce)")
let turn = 0

function show(side, [title, line]) {
  const place = demo.querySelector(`[data-screen=${side}]`), first = document.createElement("b")
  first.textContent = title
  place.replaceChildren(first, line)
  place.classList.remove("away")
}

async function run(name) {
  const now = ++turn, { to, says: words, ...screens } = tries[name], from = to === "mac" ? "phone" : "mac"
  buttons.forEach((button) => button.setAttribute("aria-pressed", button.dataset.try === name))
  says.textContent = words
  parcel.getAnimations().forEach((animation) => animation.cancel())
  show(from, screens[from])
  if (!still.matches) {
    demo.querySelector(`[data-screen=${to}]`).classList.add("away")
    const way = to === "phone" ? ["0%", "100%"] : ["100%", "0%"]
    const trip = parcel.animate([{ left: way[0], opacity: 0 }, { opacity: 1, offset: 0.15 }, { opacity: 1, offset: 0.85 }, { left: way[1], opacity: 0 }], { duration: 850, easing: "cubic-bezier(.5,0,.3,1)" })
    await trip.finished.catch(() => {})
  }
  if (now === turn) show(to, screens[to])
}

buttons.forEach((button) => button.addEventListener("click", () => run(button.dataset.try)))
show("mac", tries.file.mac)
show("phone", tries.file.phone)
