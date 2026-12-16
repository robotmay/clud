// Incremental SHA-256 (streaming in 2 MiB chunks so multi-GB files don't exhaust browser memory)
const K = new Uint32Array([
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
]);

class IncrementalSha256 {
  constructor() {
    this.h = new Uint32Array([
      0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    ]);
    this.block = new Uint8Array(64);
    this.blockLen = 0;
    this.totalBytes = 0;
    this.w = new Uint32Array(64);
  }

  compress(chunk, offset) {
    const w = this.w;
    for (let i = 0; i < 16; i++) {
      const j = offset + i * 4;
      w[i] = (chunk[j] << 24) | (chunk[j + 1] << 16) | (chunk[j + 2] << 8) | chunk[j + 3];
    }
    for (let i = 16; i < 64; i++) {
      const s0 = ((w[i - 15] >>> 7) | (w[i - 15] << 25)) ^ ((w[i - 15] >>> 18) | (w[i - 15] << 14)) ^ (w[i - 15] >>> 3);
      const s1 = ((w[i - 2] >>> 17) | (w[i - 2] << 15)) ^ ((w[i - 2] >>> 19) | (w[i - 2] << 13)) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) | 0;
    }

    let [a, b, c, d, e, f, g, h] = this.h;
    for (let i = 0; i < 64; i++) {
      const S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
      const ch = (e & f) ^ ((~e) & g);
      const temp1 = (h + S1 + ch + K[i] + w[i]) | 0;
      const S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
      const maj = (a & b) ^ (a & c) ^ (b & c);
      const temp2 = (S0 + maj) | 0;
      h = g; g = f; f = e; e = (d + temp1) | 0;
      d = c; c = b; b = a; a = (temp1 + temp2) | 0;
    }

    this.h[0] = (this.h[0] + a) | 0;
    this.h[1] = (this.h[1] + b) | 0;
    this.h[2] = (this.h[2] + c) | 0;
    this.h[3] = (this.h[3] + d) | 0;
    this.h[4] = (this.h[4] + e) | 0;
    this.h[5] = (this.h[5] + f) | 0;
    this.h[6] = (this.h[6] + g) | 0;
    this.h[7] = (this.h[7] + h) | 0;
  }

  update(bytes) {
    this.totalBytes += bytes.length;
    let offset = 0;
    if (this.blockLen > 0) {
      const take = Math.min(64 - this.blockLen, bytes.length);
      this.block.set(bytes.subarray(0, take), this.blockLen);
      this.blockLen += take;
      offset += take;
      if (this.blockLen === 64) {
        this.compress(this.block, 0);
        this.blockLen = 0;
      }
    }
    while (offset + 64 <= bytes.length) {
      this.compress(bytes, offset);
      offset += 64;
    }
    if (offset < bytes.length) {
      this.block.set(bytes.subarray(offset), 0);
      this.blockLen = bytes.length - offset;
    }
  }

  hex() {
    this.block[this.blockLen++] = 0x80;
    if (this.blockLen > 56) {
      this.block.fill(0, this.blockLen, 64);
      this.compress(this.block, 0);
      this.blockLen = 0;
    }
    this.block.fill(0, this.blockLen, 56);
    const bitsHi = Math.floor(this.totalBytes / 0x20000000);
    const bitsLo = (this.totalBytes << 3) >>> 0;
    const view = new DataView(this.block.buffer);
    view.setUint32(56, bitsHi, false);
    view.setUint32(60, bitsLo, false);
    this.compress(this.block, 0);

    return Array.from(this.h)
      .map((val) => (val >>> 0).toString(16).padStart(8, "0"))
      .join("");
  }
}

async function computeFileSha256(file, onProgress) {
  const hasher = new IncrementalSha256();
  const chunkSize = 4 * 1024 * 1024;
  let offset = 0;
  while (offset < file.size) {
    const slice = file.slice(offset, Math.min(offset + chunkSize, file.size));
    const buf = await slice.arrayBuffer();
    hasher.update(new Uint8Array(buf));
    offset += buf.byteLength;
    if (onProgress) onProgress(offset / Math.max(file.size, 1));
  }
  return hasher.hex();
}

function putBlobWithProgress(url, blob, contentType, onProgress) {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    xhr.open("PUT", url, true);
    if (contentType) xhr.setRequestHeader("Content-Type", contentType);
    xhr.upload.onprogress = (evt) => {
      if (evt.lengthComputable && onProgress) onProgress(evt.loaded);
    };
    xhr.onload = () => {
      if (xhr.status >= 200 && xhr.status < 300) {
        const etag = xhr.getResponseHeader("ETag") || "";
        resolve(etag.replace(/"/g, ""));
      } else {
        reject(new Error(`S3 upload HTTP ${xhr.status}`));
      }
    };
    xhr.onerror = () => reject(new Error("Network error uploading to S3"));
    xhr.send(blob);
  });
}

function formatBytes(bytes) {
  if (bytes === 0) return "0 B";
  const units = ["B", "KiB", "MiB", "GiB", "TiB"];
  const i = Math.floor(Math.log(bytes) / Math.log(1024));
  return `${(bytes / Math.pow(1024, i)).toFixed(i === 0 ? 0 : 1)} ${units[i]}`;
}

export const S3Uploader = {
  mounted() {
    this.csrf = document.querySelector("meta[name='csrf-token']")?.getAttribute("content") || "";
    this.input = this.el.querySelector("input[type='file']");
    this.dropzone = this.el.querySelector("[data-dropzone]");
    this.queueEl = this.el.querySelector("[data-upload-queue]");

    if (this.input) {
      this.input.addEventListener("change", (e) => {
        if (e.target.files?.length) {
          this.handleFiles(Array.from(e.target.files));
          e.target.value = "";
        }
      });
    }

    if (this.dropzone) {
      ["dragenter", "dragover"].forEach((evtName) => {
        this.dropzone.addEventListener(evtName, (e) => {
          e.preventDefault();
          this.dropzone.classList.add("border-sky-400", "bg-sky-500/10");
        });
      });

      ["dragleave", "drop"].forEach((evtName) => {
        this.dropzone.addEventListener(evtName, (e) => {
          e.preventDefault();
          this.dropzone.classList.remove("border-sky-400", "bg-sky-500/10");
        });
      });

      this.dropzone.addEventListener("drop", (e) => {
        const files = Array.from(e.dataTransfer?.files || []);
        if (files.length) this.handleFiles(files);
      });
    }
  },

  async handleFiles(files) {
    const domainHost = this.el.dataset.domainHost;
    const folderPath = this.el.dataset.folderPath || "";
    const expiresSelect = this.el.querySelector("[name='expires_in']");
    const publicCheckbox = this.el.querySelector("[name='is_public']");
    const expiresIn = expiresSelect ? expiresSelect.value : "";
    const isPublic = publicCheckbox ? publicCheckbox.checked : false;

    for (const file of files) {
      await this.uploadSingleFile(file, {domainHost, folderPath, expiresIn, isPublic});
    }
  },

  createRow(filename, size) {
    const row = document.createElement("div");
    row.className = "rounded-lg bg-slate-900 border border-slate-800 px-3 py-2 text-xs space-y-1.5";
    row.innerHTML = `
      <div class="flex items-center justify-between gap-2">
        <span class="font-mono text-slate-200 truncate"></span>
        <span class="text-slate-400 whitespace-nowrap" data-status>Preparing...</span>
      </div>
      <div class="w-full h-1.5 bg-slate-800 rounded-full overflow-hidden">
        <div class="h-full bg-sky-500 transition-all duration-150" style="width: 0%" data-bar></div>
      </div>
    `;
    row.querySelector("span").textContent = `${filename} (${formatBytes(size)})`;
    this.queueEl?.prepend(row);
    return {
      row,
      statusEl: row.querySelector("[data-status]"),
      barEl: row.querySelector("[data-bar]")
    };
  },

  async uploadSingleFile(file, opts) {
    const ui = this.createRow(file.name, file.size);
    const targetPath = opts.folderPath ? `${opts.folderPath}/${file.name}` : file.name;

    try {
      ui.statusEl.textContent = "Hashing SHA-256...";
      const sha256 = await computeFileSha256(file, (pct) => {
        ui.barEl.style.width = `${Math.round(pct * 15)}%`;
      });

      ui.statusEl.textContent = "Initiating upload...";
      const initPayload = {
        domain: opts.domainHost,
        path: targetPath,
        size_bytes: file.size,
        sha256,
        content_type: file.type || "application/octet-stream",
        is_public: opts.isPublic,
        create_share_link: true
      };
      if (opts.expiresIn) initPayload.expires_in = opts.expiresIn;

      const initResp = await fetch("/api/v1/uploads/init", {
        method: "POST",
        headers: {"Content-Type": "application/json", "X-CSRF-Token": this.csrf},
        body: JSON.stringify(initPayload)
      });
      const initData = await initResp.json();
      if (!initResp.ok) throw new Error(initData.message || initData.error || "Init failed");

      let completedParts = [];
      if (initData.mode === "single") {
        ui.statusEl.textContent = "Uploading to S3...";
        await putBlobWithProgress(initData.put_url, file, file.type || "application/octet-stream", (loaded) => {
          const pct = 15 + Math.round((loaded / Math.max(file.size, 1)) * 80);
          ui.barEl.style.width = `${pct}%`;
        });
      } else {
        const partSize = initData.part_size;
        const totalParts = initData.total_parts;
        const urlMap = new Map(initData.parts.map((p) => [p.part_number, p.url]));
        let uploadedBytes = 0;

        for (let partNum = 1; partNum <= totalParts; partNum++) {
          if (!urlMap.has(partNum)) {
            const batch = [];
            for (let j = partNum; j < Math.min(partNum + 100, totalParts + 1); j++) batch.push(j);
            const partsResp = await fetch(`/api/v1/uploads/${initData.upload_id}/parts`, {
              method: "POST",
              headers: {"Content-Type": "application/json", "X-CSRF-Token": this.csrf},
              body: JSON.stringify({part_numbers: batch})
            });
            const partsData = await partsResp.json();
            if (!partsResp.ok) throw new Error(partsData.message || "Failed signing parts");
            partsData.parts.forEach((p) => urlMap.set(p.part_number, p.url));
          }

          const start = (partNum - 1) * partSize;
          const end = Math.min(start + partSize, file.size);
          const blob = file.slice(start, end);
          ui.statusEl.textContent = `Uploading part ${partNum}/${totalParts}...`;

          const etag = await putBlobWithProgress(urlMap.get(partNum), blob, null, (loaded) => {
            const pct = 15 + Math.round(((uploadedBytes + loaded) / Math.max(file.size, 1)) * 80);
            ui.barEl.style.width = `${pct}%`;
          });
          uploadedBytes += blob.size;
          completedParts.push({part_number: partNum, etag});
        }
      }

      ui.statusEl.textContent = "Verifying SHA-256...";
      ui.barEl.style.width = "96%";
      const completeResp = await fetch(`/api/v1/uploads/${initData.upload_id}/complete`, {
        method: "POST",
        headers: {"Content-Type": "application/json", "X-CSRF-Token": this.csrf},
        body: JSON.stringify({parts: completedParts})
      });
      const completeData = await completeResp.json();
      if (!completeResp.ok) throw new Error(completeData.message || completeData.error || "Complete failed");

      ui.barEl.style.width = "100%";
      ui.barEl.classList.remove("bg-sky-500");
      ui.barEl.classList.add("bg-emerald-500");
      ui.statusEl.textContent = "Uploaded ✓";
      ui.statusEl.classList.add("text-emerald-400");

      this.pushEvent("upload_completed", {file_id: completeData.file.id});
      setTimeout(() => ui.row.remove(), 4000);
    } catch (err) {
      ui.barEl.classList.remove("bg-sky-500");
      ui.barEl.classList.add("bg-rose-500");
      ui.statusEl.textContent = `Failed: ${err.message}`;
      ui.statusEl.classList.add("text-rose-400");
    }
  }
};

export const CopyToClipboard = {
  mounted() {
    this.el.addEventListener("click", async () => {
      const text = this.el.dataset.copyText;
      if (!text) return;
      try {
        await navigator.clipboard.writeText(text);
        const orig = this.el.textContent;
        this.el.textContent = "Copied!";
        setTimeout(() => {
          this.el.textContent = orig;
        }, 1500);
      } catch (_err) {}
    });
  }
};
