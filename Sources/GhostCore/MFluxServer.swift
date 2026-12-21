import Foundation

/// The small server Ghost State runs mflux with: mflux itself only has commands, each loading the model
/// again. It keeps one model loaded and answers the part of stable-diffusion.cpp's job API that
/// `ImageJob` uses, so both engines are asked, watched and cancelled the same way.
///
/// Kept here as text and written beside the engine's files at each start, so the app, its helper and the
/// command line always run the version they were built with.
enum MFluxServer {
    static let source = #"""
# Written by Ghost State at each start; changes here are lost.
import argparse, base64, hmac, importlib, io, json, os, queue, shutil, sys, tempfile, threading, time, traceback, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# module, class that draws from words, (module, class) that changes pictures, ModelConfig, latent creator
FAMILIES = {
    "ideogram-4.6": ("mflux.models.ideogram4_6", "Ideogram46", ("mflux.models.ideogram4_6", "Ideogram46Edit"),
                     "ideogram4_6_dev", ("mflux.models.ideogram4_6.latent_creator", "Ideogram46LatentCreator")),
    "flux2-klein-4b": ("mflux.models.flux2.variants", "Flux2Klein", ("mflux.models.flux2.variants", "Flux2KleinEdit"),
                       "flux2_klein_4b", ("mflux.models.flux2.latent_creator.flux2_latent_creator", "Flux2LatentCreator")),
    "z-image-turbo": ("mflux.models.z_image.variants", "ZImage", None,
                      "z_image_turbo", ("mflux.models.z_image.latent_creator.z_image_latent_creator", "ZImageLatentCreator")),
    "qwen-image-2.1-turbo": ("mflux.models.qwen21.variants.txt2img.qwen_image_21", "QwenImage21",
                             ("mflux.models.qwen21.variants.edit.qwen_image_21_edit", "QwenImage21Edit"),
                             "qwen_image_21_turbo", ("mflux.models.qwen21.latent_creator.qwen21_latent_creator", "Qwen21LatentCreator")),
}
KEEP_SECONDS = 300      # how long a finished job can still be read
MAX_BODY = 96 << 20

lock = threading.Lock()
jobs, waiting = {}, queue.Queue()


class Cancelled(Exception):
    pass


def load(name):
    module, cls = name
    return getattr(importlib.import_module(module), cls)


class Studio:
    """The loaded model. Everything here runs on the main thread, where MLX put the weights."""

    def __init__(self, path, family):
        import mlx.core as mx
        from mflux.models.common.config import ModelConfig
        # MLX keeps freed memory for reuse, without a limit unless given one: drawing one picture took 30 GB.
        mx.set_cache_limit(1 << 30)
        module, words, changes, config, creator = FAMILIES[family]
        self.words = load((module, words))
        self.changes = changes and load(changes)
        try:
            self.creator = load(creator)
        except Exception:
            self.creator = None     # only early views need it
        self.model = self.words(model_path=path, model_config=getattr(ModelConfig, config)())
        self.model.callbacks.register(self)
        self.job = None
        self.path = path
        self.last = None
        self.let_encoder_go()

    def let_encoder_go(self):
        """Gives back the text encoder's memory (over half of some models). It only reads the prompt, before the
        drawing starts. Its weights are pointed at their files again, and MLX reads them in when next used."""
        import glob
        import mlx.core as mx
        from mlx.utils import tree_flatten
        encoder = getattr(self.model, "text_encoder", None)
        files = glob.glob(os.path.join(self.path, "text_encoder", "*.safetensors"))
        if encoder is None or not files:
            return
        try:
            held = {k: (v.shape, v.dtype) for k, v in tree_flatten(encoder.parameters())}
            fresh = {}
            for f in files:
                fresh.update(mx.load(f))
            # Only an exact match: anything else (other names, another precision) is kept as it is.
            if held == {k: (v.shape, v.dtype) for k, v in fresh.items()}:
                encoder.load_weights(list(fresh.items()))
        except Exception as e:
            print("the text encoder stays in memory:", e, file=sys.stderr, flush=True)
        mx.clear_cache()

    def call_before_loop(self, seed, prompt, latents, config, **_):
        import mlx.core as mx
        mx.eval(latents)
        self.last = latents
        self.let_encoder_go()

    @staticmethod
    def positions(config):
        """Where each step starts and the last ends, on whatever scale the model counts noise."""
        n = config.num_inference_steps
        if "ideogram-4.6" in str(config.model_config.model_name).lower():
            from mflux.models.ideogram4_6.model.ideogram4_6_scheduler import Ideogram46Scheduler
            starts, ends = Ideogram46Scheduler.make_timesteps(n, config.height, config.width)
            return [float(starts[n - 1])] + [float(ends[n - 1 - i]) for i in range(n)]
        return [float(s) for s in config.scheduler.sigmas][: n + 1]

    def call_in_loop(self, t, seed, prompt, latents, config, time_steps, **_):
        import mlx.core as mx
        mx.eval(latents)
        before, self.last = self.last, latents
        job = self.job
        if job["cancel"]:
            raise Cancelled()
        with lock:
            job["progress"].update(stage="sampling", completed=t + 1, total=config.num_inference_steps, unit="steps")
        if job["body"].get("preview") and t + 1 < config.num_inference_steps:
            try:
                # Where the drawing is heading: this step carried on in a straight line to the end. The
                # drawing itself is mostly noise until the last few steps.
                at = self.positions(config)
                view = self.early_view(latents + (latents - before) * ((at[-1] - at[t + 1]) / (at[t + 1] - at[t])), config)
                with lock:
                    job["preview"] = {"pass": job["progress"]["pass"], "step": t + 1, "b64_json": view}
            except Exception as e:
                job["body"]["preview"] = None
                print("no early views:", e, file=sys.stderr, flush=True)

    def early_view(self, latents, config):
        """A quarter-size picture of the work so far: decoding it whole at each step would take longer than drawing."""
        import mlx.core as mx
        import numpy as np
        from PIL import Image
        vae = self.model.vae
        x = self.creator.unpack_latents(latents=latents, height=config.height, width=config.width)
        five = x.ndim == 5
        if five:
            x = x[:, :, 0]
        b, c, h, w = x.shape
        n = 4 if min(h, w) >= 32 else 2
        x = x[:, :, : h // n * n, : w // n * n].reshape(b, c, h // n, n, w // n, n).mean(axis=(3, 5))
        if five:
            x = x[:, :, None]
        packed = hasattr(vae, "decode_packed_latents") and x.shape[1] > getattr(vae, "latent_channels", 32)
        out = vae.decode_packed_latents(x) if packed else vae.decode(x)
        if out.ndim == 5:
            out = out[:, :, 0]
        rgb = mx.clip(out[0, :3] / 2 + 0.5, 0, 1).transpose(1, 2, 0).astype(mx.float32)
        return encode(Image.fromarray((np.array(rgb) * 255).astype("uint8")), "png")

    def draw(self, job):
        body, images = job["body"], []
        folder = tempfile.mkdtemp(prefix="ghoststate-mflux-")
        try:
            refs = []
            for i, data in enumerate(body.get("ref_images") or []):
                refs.append(os.path.join(folder, f"{i}.png"))
                with open(refs[-1], "wb") as f:
                    f.write(base64.b64decode(data))
            if refs and not self.changes:
                raise ValueError("This model draws from words only.")
            sampling = body.get("sample_params") or {}
            for i in range(max(1, int(body.get("batch_count") or 1))):
                with lock:
                    job["progress"].update({"stage": "conditioning", "completed": None, "total": None, "unit": None, "pass": i + 1})
                args = dict(seed=int(body.get("seed") or 0) + i, prompt=body["prompt"], width=int(body.get("width") or 1024), height=int(body.get("height") or 1024))
                if sampling.get("sample_steps"):
                    args["num_inference_steps"] = int(sampling["sample_steps"])
                # The two classes hold the same parts and differ only in how they draw: one copy of the weights does for both.
                self.model.__class__ = self.changes if refs else self.words
                if refs:
                    args["image_paths"] = refs
                self.job = job
                image = self.model.generate_image(**args).image
                images.append({"index": i, "b64_json": encode(image, body.get("output_format") or "png")})
                if job["cancel"]:
                    raise Cancelled()
            return images
        finally:
            self.job = self.last = None
            shutil.rmtree(folder, ignore_errors=True)
            cache = getattr(self.model, "prompt_cache", None)
            if cache is not None and len(cache) > 8:
                cache.clear()
            import mlx.core as mx
            mx.clear_cache()


def encode(image, kind):
    out = io.BytesIO()
    if kind == "jpeg":
        image = image.convert("RGB")
    image.save(out, {"jpeg": "JPEG", "webp": "WEBP"}.get(kind, "PNG"))   # no metadata: the picture only
    return base64.b64encode(out.getvalue()).decode()


def public(job):
    now = time.time()
    progress = dict(job["progress"], elapsed_ms=int(((job["completed"] or now) - job["started"]) * 1000) if job["started"] else 0)
    out = {"id": job["id"], "kind": "img_gen", "status": job["status"], "progress": progress, "preview": job["preview"], "result": job["result"], "error": job["error"]}
    if job["status"] != "generating":
        out["preview"] = None
    return out


def work(studio):
    while True:
        job = waiting.get()
        if job["status"] != "queued":
            continue
        with lock:
            job.update(status="generating", started=time.time())
        try:
            job["result"] = {"output_format": job["body"].get("output_format") or "png", "images": studio.draw(job)}
            status = "completed"
        except Cancelled:
            status, job["error"] = "cancelled", {"code": "cancelled", "message": "job cancelled by client"}
        except Exception as e:
            traceback.print_exc()
            status, job["error"] = "failed", {"code": "generation_failed", "message": str(e) or type(e).__name__}
        with lock:
            job.update(status=status, completed=time.time(), body={})
            print(job["id"], status, f"{job['completed'] - job['started']:.1f} s", flush=True)


def handler(key, name):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def send(self, status, value):
            data = json.dumps(value).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def refused(self):
            # Web pages send an Origin; a page that renamed itself to this address shows in Host.
            host = (self.headers.get("Host") or "").rsplit(":", 1)[0]
            if self.headers.get("Origin") or host not in ("127.0.0.1", "localhost"):
                self.close_connection = True
                self.send(403, {"error": {"message": "Browser requests are not accepted"}})
                return True
            if not hmac.compare_digest((self.headers.get("Authorization") or "").encode(), b"Bearer " + key.encode()):
                self.close_connection = True
                self.send(401, {"error": {"message": "Wrong key"}})
                return True
            return False

        def do_GET(self):
            if self.refused():
                return
            if self.path == "/sdcpp/v1/capabilities":
                return self.send(200, {"model": {"name": name}})
            with lock:
                job = jobs.get(self.path.rsplit("/", 1)[-1]) if self.path.startswith("/sdcpp/v1/jobs/") else None
                value = job and public(job)
            self.send(200, value) if value else self.send(404, {"error": {"message": "Not found"}})

        def do_POST(self):
            if self.refused():
                return
            length = int(self.headers.get("Content-Length") or 0)
            if length > MAX_BODY:
                self.close_connection = True
                return self.send(413, {"error": {"message": "Too large"}})
            data = self.rfile.read(length)
            if self.path.startswith("/sdcpp/v1/jobs/") and self.path.endswith("/cancel"):
                with lock:
                    job = jobs.get(self.path.split("/")[-2])
                    if job:
                        job["cancel"] = True
                        if job["status"] == "queued":
                            job.update(status="cancelled", completed=time.time(), error={"code": "cancelled", "message": "job cancelled by client"})
                    value = job and public(job)
                return self.send(200, value) if value else self.send(404, {"error": {"message": "Not found"}})
            if self.path != "/sdcpp/v1/img_gen":
                return self.send(404, {"error": {"message": "Not found"}})
            try:
                body = json.loads(data)
                assert isinstance(body, dict) and str(body.get("prompt") or "").strip()
            except Exception:
                return self.send(400, {"error": {"message": "Send JSON with a prompt"}})
            if body.get("mask_image"):
                return self.send(400, {"error": {"message": "This engine changes whole pictures, not a marked part of one."}})
            job = {"id": "job_" + uuid.uuid4().hex, "status": "queued", "body": body, "cancel": False, "started": None, "completed": None, "preview": None, "result": None,
                   "error": None, "progress": {"stage": "queued", "completed": None, "total": None, "unit": None, "pass": 0}}
            with lock:
                for old in [j for j in jobs.values() if j["completed"] and time.time() - j["completed"] > KEEP_SECONDS]:
                    del jobs[old["id"]]
                if sum(j["status"] in ("queued", "generating") for j in jobs.values()) >= 32:
                    return self.send(429, {"error": {"message": "Too many pictures are waiting"}})
                jobs[job["id"]] = job
            waiting.put(job)
            self.send(202, {"id": job["id"], "status": "queued"})

    return Handler


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--model", required=True)
    p.add_argument("--family", required=True, choices=sorted(FAMILIES))
    p.add_argument("--port", type=int, required=True)
    a = p.parse_args()
    key = os.environ.pop("GHOSTSTATE_ENGINE_KEY", "")
    if len(key) < 32:
        sys.exit("No key was given")
    print("loading", a.model, flush=True)
    started = time.time()
    studio = Studio(a.model, a.family)
    server = ThreadingHTTPServer(("127.0.0.1", a.port), handler(key, os.path.basename(a.model.rstrip("/"))))
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    print(f"loaded in {time.time() - started:.1f} s, listening on 127.0.0.1:{a.port}", flush=True)
    work(studio)


main()
"""#
}
