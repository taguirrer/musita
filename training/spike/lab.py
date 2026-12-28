"""The two pages of the recording test (see lab_run.py): reading sentences, and picking blind
what was said. Served to this Mac only, opened in the browser; the words, sentences and audio go
from memory to the page, and to disk only encrypted with the app's key.

    python lab.py record | review | delete
    python lab.py leave-out < words, one a line
"""

import json
import random
import secrets
import shutil
import subprocess
import sys
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import numpy as np

import common
import lab_run
import voice

HERE = Path(__file__).parent
PLAN = lab_run.LAB / "plan.sealed"
EACH = 5
SENTENCES = {
    "persona": [
        "Le he preguntado a {x} si puede venir mañana.", "Ayer estuve hablando con {x} un buen rato.",
        "{x} me ha dicho que lo mira esta tarde.", "Creo que {x} todavía no lo sabe.",
        "Mándale un mensaje a {x} cuando termines.", "La reunión con {x} es a las cuatro y media.",
        "¿Has visto lo que ha escrito {x} en el chat?", "Esto lo decidimos {x} y yo la semana pasada.",
        "Si no contesta {x}, lo hacemos nosotros.", "Pásale el documento a {x} para que lo revise.",
        "Me gustaría que {x} estuviera en la llamada.", "Al final fue {x} quien encontró el problema."],
    "nombre": [
        "Lo tienes todo apuntado en {x}, míralo allí.", "Esta mañana {x} no funcionaba bien.",
        "Tenemos que revisar los datos de {x} antes del viernes.", "¿Sabes si {x} tiene una opción para eso?",
        "He estado probando {x} y me gusta bastante.", "Abre {x} y busca la última versión.",
        "Con {x} tardamos la mitad de tiempo.", "El problema no es {x}, es cómo lo usamos.",
        "Vamos a dejar de usar {x} a final de mes.", "Me han escrito de {x} por lo de la factura.",
        "Hay que conectar {x} con lo demás.", "Busca en {x} y me dices qué encuentras."],
    "lugar": [
        "Mañana por la mañana voy a {x}.", "Llevo toda la semana en {x} y vuelvo el jueves.",
        "Hemos quedado en {x} a las siete.", "Desde {x} se tarda media hora.",
        "¿Cuándo fue la última vez que estuviste en {x}?", "En {x} hace mucho más calor que aquí.",
        "La oficina de {x} cierra a mediodía.", "Me han dicho que {x} está muy bien en otoño.",
        "Pasamos por {x} antes de volver a casa.", "El envío sale de {x} esta tarde."],
    "otra": [
        "La palabra es {x}, tal como suena.", "He escrito {x} en el título.",
        "Cuando digo {x}, me refiero a esto.", "Pon {x} al principio de la frase.",
        "Aquí debería decir {x} y no otra cosa.", "No sé si {x} es lo más adecuado.",
        "Cambia eso por {x}, por favor.", "En el texto aparece {x} dos veces."],
}


class Record:
    page = "lab_record.html"

    def __init__(self, secret):
        self.secret, self.terms = secret, lab_run.terms(secret)
        self.done, self.check, self.audio = {}, {}, {}
        for audio, _, m in lab_run.phrases(secret, unchecked=True):
            if m.get("check"):
                self.check[m["id"]], self.audio[m["id"]] = m, audio
            else:
                self.done[(m["term"], m["n"])] = m["id"]
        self.real = [t for a, t, _ in lab_run.dictations(secret)]

    def state(self):
        kinds = lab_run.sealed(PLAN, self.secret, {})
        read = lambda k: sum(t == k for t, _ in self.done) + sum(m["term"] == k for m in self.check.values())
        said = lambda k: sum(lab_run.user_spike.times(k, t) > 0 for t in self.real)
        return {"check": len(self.check), "terms": sorted(
            ({"key": k, "text": t, "kind": kinds.get(k, ""), "read": read(k), "said": said(k)} for k, t in self.terms.items()),
            key=lambda t: (t["read"] > 0, -t["said"]))}

    def plan(self, kinds):
        """The sentences to read: no two words get the same ones while there are enough."""
        kinds = {k: v for k, v in kinds.items() if k in self.terms and v in SENTENCES}
        voice.write(PLAN, kinds, self.secret)
        used, out = dict.fromkeys(SENTENCES, 0), []
        for key, kind in kinds.items():
            for n in range(EACH):
                line = SENTENCES[kind][used[kind] % len(SENTENCES[kind])]
                used[kind] += 1
                out.append({"term": key, "n": n, "text": line.replace("{x}", self.terms[key]), "done": (key, n) in self.done})
        random.Random(0).shuffle(out)
        return [{"id": i, "text": m["text"], "heard": m["heard"], "done": False} for i, m in self.check.items()] + out

    def checked(self, item, text):
        """A sentence taken from a dictation, with what was really said; None leaves it out."""
        meta = self.check.get(item)
        if not meta:
            raise ValueError("Esa frase ya no está.")
        path = lab_run.LAB / "phrases" / f"{item}.voice"
        if text is None:
            path.unlink()
        elif self.terms[meta["term"]] not in text:
            raise ValueError("La frase tiene que llevar la palabra. Si no la dijiste, descártala.")
        else:
            voice.write(path, {**meta, "text": " ".join(text.split()), "check": False}, self.secret, self.audio[item])
            self.done[(meta["term"], meta["n"])] = item
        del self.check[item]

    def save(self, term, n, text, audio):
        if term not in self.terms or common.normalize(self.terms[term]) not in common.normalize(text):
            raise ValueError("La frase tiene que llevar la palabra.")
        if not 0.6 <= len(audio) / common.SAMPLE_RATE <= 30:
            raise ValueError("La grabación tiene que durar entre 1 y 30 segundos.")
        if np.abs(audio).max() < 0.01:
            raise ValueError("No se oye nada: revisa el micrófono.")
        name = self.done.get((term, n)) or str(uuid.uuid4())
        voice.write(lab_run.LAB / "phrases" / f"{name}.voice", {"id": name, "term": term, "word": self.terms[term], "n": n, "text": " ".join(text.split())},
                    self.secret, audio)
        self.done[(term, n)] = name

    def finish(self):
        """Queues the training. Any sentence is enough; what is missing just isn't trained on."""
        if self.done and subprocess.run(["pgrep", "-f", "when_idle.sh user-lab"], capture_output=True).returncode:
            subprocess.Popen(["./when_idle.sh", "user-lab", sys.executable, "lab_run.py", "run"], cwd=HERE,
                             env={**__import__("os").environ, "IDLE": "60"}, start_new_session=True,
                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


class Review:
    page = "lab_review.html"

    def __init__(self, secret):
        self.secret = secret
        self.versions = lab_run.disagreements(lab_run.sealed(lab_run.PROGRESS, secret, {}))
        self.verdicts = lab_run.sealed(lab_run.VERDICTS, secret, {})
        self.audio = {m["id"]: a for a, _, m in voice.load() if m["id"] in self.versions}

    def state(self):
        out = []
        for i in sorted(self.audio):
            texts = list(self.versions[i])
            random.shuffle(texts)  # nothing tells which model wrote which
            out.append({"id": i, "options": texts, "done": i in self.verdicts})
        return {"items": out}

    def save(self, item, text):
        """`text` is what was said, or None when it can't be made out."""
        if item not in self.audio:
            raise ValueError("Ese dictado ya no está.")
        self.verdicts[item] = {"text": " ".join(text.split()) if text else None}
        voice.write(lab_run.VERDICTS, self.verdicts, self.secret)

    def finish(self):
        pass


def wav(audio):
    import io
    import wave

    out = io.BytesIO()
    with wave.open(out, "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(common.SAMPLE_RATE)
        f.writeframes((np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes())
    return out.getvalue()


def serve(app, port=0, show=True):
    token = secrets.token_urlsafe(24)

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def reply(self, body, kind="application/json", code=200):
            body = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
            self.send_response(code)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            self.wfile.write(body)

        def allowed(self):
            """Only the page opened from here: not other sites, nor another name for this address."""
            given = self.headers.get("X-Token") or parse_qs(urlparse(self.path).query).get("t", [""])[0]
            ok = self.headers.get("Host") == f"127.0.0.1:{server.server_port}" and secrets.compare_digest(given.encode(), token.encode())
            if not ok:
                self.reply({"error": "no"}, code=403)
            return ok

        def do_GET(self):
            if not self.allowed():
                return
            path = urlparse(self.path).path
            if path == "/":
                self.reply((HERE / app.page).read_bytes(), "text/html; charset=utf-8")
            elif path == "/state":
                self.reply(app.state())
            elif path.startswith("/audio/") and path[7:] in getattr(app, "audio", {}):
                self.reply(wav(app.audio[path[7:]]), "audio/wav")
            else:
                self.reply({"error": "no"}, code=404)

        def do_POST(self):
            if not self.allowed():
                return
            body = self.rfile.read(min(int(self.headers.get("Content-Length", 0)), 40_000_000))
            path = urlparse(self.path).path
            try:
                if path == "/plan":
                    self.reply(app.plan(json.loads(body)))
                elif path == "/phrase":
                    head, _, pcm = body.partition(b"\n")
                    head = json.loads(head)
                    app.save(head["term"], head["n"], head["text"], np.frombuffer(pcm, dtype="<f4"))
                    self.reply({})
                elif path == "/checked":
                    app.checked(**json.loads(body))
                    self.reply({})
                elif path == "/verdict":
                    app.save(**json.loads(body))
                    self.reply({})
                elif path == "/finish":
                    app.finish()
                    self.reply({})
                    threading.Thread(target=server.shutdown).start()
                else:
                    self.reply({"error": "no"}, code=404)
            except ValueError as error:
                self.reply({"error": str(error)}, code=400)

    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    url = f"http://127.0.0.1:{server.server_port}/?t={token}"
    if show:
        subprocess.run(["open", url])
        print("Página abierta en el navegador. Ctrl-C aquí la cierra; lo guardado se queda.", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return url


def main():
    what = sys.argv[1:]
    if what == ["record"]:
        serve(Record(voice.key()))
    elif what == ["review"]:
        app = Review(voice.key())
        if not app.audio:
            sys.exit("Nada que revisar todavía.")
        serve(app)
    elif what == ["leave-out"]:
        secret = voice.key()
        words = {common.normalize(line) for line in sys.stdin} - {""}
        if unknown := len(words - set(lab_run.terms(secret))):
            sys.exit(f"{unknown} no están entre las palabras de la prueba.")
        voice.write(lab_run.LEFT_OUT, sorted(words.union(lab_run.sealed(lab_run.LEFT_OUT, secret, []))), secret)
        print(f"{len(words)} fuera de la prueba. Sus grabaciones siguen guardadas.")
    elif what == ["delete"]:
        shutil.rmtree(lab_run.LAB, ignore_errors=True)
        print("Borradas las grabaciones y transcripciones de la prueba.")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
