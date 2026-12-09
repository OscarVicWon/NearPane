import sodium from "libsodium-wrappers";

const DATABASE = "nearpane-web-identity";
const STORE = "identity";

function loadSeed(): Promise<Uint8Array> {
  return new Promise((resolve, reject) => {
    const open = indexedDB.open(DATABASE, 1);
    open.onupgradeneeded = () => { open.result.createObjectStore(STORE); };
    open.onerror = () => reject(open.error);
    open.onblocked = () => reject(new Error("Browser identity storage is busy"));
    open.onsuccess = () => {
      const database = open.result;
      const transaction = database.transaction(STORE, "readwrite");
      const store = transaction.objectStore(STORE);
      let seed: Uint8Array;
      transaction.onabort = () => { database.close(); reject(transaction.error); };
      transaction.oncomplete = () => { database.close(); resolve(seed); };
      const read = store.get("signing-seed");
      read.onsuccess = () => {
        const saved = read.result;
        if (saved instanceof Uint8Array && saved.length === sodium.crypto_sign_SEEDBYTES) {
          seed = saved;
        } else {
          seed = sodium.randombytes_buf(sodium.crypto_sign_SEEDBYTES);
          store.put(seed, "signing-seed");
        }
      };
    };
  });
}

export type BrowserIdentity = Awaited<ReturnType<typeof loadBrowserIdentity>>;

export async function loadBrowserIdentity() {
  await sodium.ready;
  const seed = await loadSeed();
  const key = sodium.crypto_sign_seed_keypair(seed);
  seed.fill(0);
  return key;
}
