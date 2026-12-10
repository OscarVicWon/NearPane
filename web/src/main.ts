import {
  ControlKey,
  ImageQuality,
  KeyboardMode,
  Message,
  OptionMessage_BoolOption,
  SupportedDecoding_PreferCodec,
  type DisplayInfo,
  type KeyEvent,
  type PeerInfo,
} from "./generated/message";
import { LanCryptoSession } from "./crypto";
import { loadBrowserIdentity, type BrowserIdentity } from "./browser-identity";
import {
  supportedVideoCodecs,
  coalescePointerSample,
  initialPointerSample,
  type PointerSample,
  type SelectedVideoCodec,
} from "./capabilities";
import { mapCanvasPoint, mouseMask, normalizeFingerprint } from "./protocol";
import { localizeDocument, translate, type TranslationKey } from "./i18n";
import { TouchControls, type TouchAction, type TouchPoint } from "./touch";
import { nativeCanvasLayout, trackpadArea } from "./viewport";
import { loadViewerPreferences, preferredDisplay, saveViewerPreferences, type ViewerPreferences } from "./viewer-preferences";
import { activeShortcuts, availableShortcuts, shortcutKeyEvent } from "./shortcuts";
import { ReceiveMeter } from "./receive-meter";
import {
  closeVideoDecoder,
  decodeVideoBatch,
  initialDecoderRecoveryState,
  initialVideoDecodeState,
  requestDecoderRecovery,
  videoCodec,
  resettableVideoDecoder,
  type DecoderRecoveryState,
  type VideoDecodeState,
} from "./video";

interface ServerInfo {
  app_name: string;
  device_name: string;
  fingerprint: string;
  version: string;
  secure: boolean;
  certificate_mode: "local-ca" | "custom";
  ca_certificate_url: string;
  video_worker_url: string;
  permission_profile: "view-only" | "control";
}

interface Credentials {
  username: string;
  password: string;
  token: string;
  identity: BrowserIdentity;
}

const MAX_PASSWORD_LENGTH = 256;
const RECONNECT_WINDOW = 30_000;
const encoder = new TextEncoder();
const appleBrowser = navigator.vendor === "Apple Computer, Inc." || /iPad|iPhone/.test(navigator.userAgent);
const locale = localizeDocument();
const t = (key: TranslationKey): string => translate(locale, key);

function requiredElement<T extends HTMLElement>(id: string): T {
  const element = document.getElementById(id);
  if (!element) throw new Error(`页面元素缺失：${id}`);
  return element as T;
}

const connectPanel = requiredElement<HTMLElement>("connect-panel");
const viewerPanel = requiredElement<HTMLElement>("viewer-panel");
const loginForm = requiredElement<HTMLFormElement>("login-form");
const usernameInput = requiredElement<HTMLInputElement>("username");
const passwordInput = requiredElement<HTMLInputElement>("password");
const connectButton = requiredElement<HTMLButtonElement>("connect");
const disconnectButton = requiredElement<HTMLButtonElement>("disconnect");
const cancelReconnectButton = requiredElement<HTMLButtonElement>("cancel-reconnect");
const fullscreenButton = requiredElement<HTMLButtonElement>("fullscreen");
const nativeSizeButton = requiredElement<HTMLButtonElement>("native-size");
const nativeSizeHelp = requiredElement<HTMLElement>("native-size-help");
const trackpadButton = requiredElement<HTMLButtonElement>("trackpad");
const trackpadPointer = requiredElement<HTMLElement>("trackpad-pointer");
const trackpadHelp = requiredElement<HTMLElement>("trackpad-help");
const viewport = requiredElement<HTMLElement>("screen-viewport");
const canvas = requiredElement<HTMLCanvasElement>("screen");
const deviceName = requiredElement<HTMLElement>("device-name");
const fingerprintElement = requiredElement<HTMLElement>("fingerprint");
const statusElement = requiredElement<HTMLElement>("status");
const viewerStatus = requiredElement<HTMLElement>("viewer-status");
const connectionStats = requiredElement<HTMLElement>("connection-stats");
const connectionDetails = requiredElement<HTMLElement>("connection-details");
const latencyReadout = requiredElement<HTMLElement>("latency");
const bitrateReadout = requiredElement<HTMLElement>("bitrate");
const targetBitrateReadout = requiredElement<HTMLElement>("target-bitrate");
const droppedReadout = requiredElement<HTMLElement>("dropped-frames");
const trustPanel = requiredElement<HTMLElement>("trust-panel");
const caCertificateLink = requiredElement<HTMLAnchorElement>("ca-certificate");
const displaySelect = requiredElement<HTMLSelectElement>("display");
const qualitySelect = requiredElement<HTMLSelectElement>("quality");
const keyboardButton = requiredElement<HTMLButtonElement>("keyboard");
const keyboardPanel = requiredElement<HTMLElement>("keyboard-panel");
const textInput = requiredElement<HTMLInputElement>("text-input");
const sendTextButton = requiredElement<HTMLButtonElement>("send-text");
const shortcutButtons = requiredElement<HTMLElement>("shortcut-buttons");
const shortcutChoices = requiredElement<HTMLElement>("shortcut-choices");
const viewerStorage = {
  getItem: (key: string) => localStorage.getItem(key),
  setItem: (key: string, value: string) => localStorage.setItem(key, value),
};

let serverInfo: ServerInfo;
let socket: WebSocket | undefined;
let cryptoSession: LanCryptoSession | undefined;
let secured = false;
let authenticated = false;
let connectionAttempt = 0;
let preparingConnection = false;
let resumeToken = "";
let reconnectDeadline = 0;
let reconnectTimer: number | undefined;
let reconnectExpiry: number | undefined;
let reconnectDelay = 500;
let resumeDisplay: number | undefined;
let lastHostMessageAt = 0;
let nativeSize = false;
let trackpadMode = false;
let trackpadPoint: TouchPoint | undefined;
let viewportOffset: TouchPoint = { x: 0, y: 0 };
let remoteDisplay: DisplayInfo | undefined;
let peerInfo: PeerInfo | undefined;
let decoder: VideoDecoder | undefined;
let videoWorker: Worker | undefined;
let canvasTransferred = false;
let selectedCodec: SelectedVideoCodec | undefined;
let supportedCodecs: SelectedVideoCodec[] = [];
let decoderConfig: VideoDecoderConfig | undefined;
let videoDecodeState: VideoDecodeState = initialVideoDecodeState();
let pendingPointerSample = initialPointerSample();
let pointerAnimationFrame: number | undefined;
let activePointerButton = 0;
let lastFrameRenderedAt = 0;
let renderedFrames = 0;
let receiveMeter = new ReceiveMeter();
let receivedDelaySample = false;
let preferences: ViewerPreferences = { quality: ImageQuality.Balanced, nativeSize: false };
let hostFingerprint = "";
let videoAckPending = false;
let decoderRecoveryState: DecoderRecoveryState = initialDecoderRecoveryState();
let firstDecoderError = "";

function setStatus(message: string, error = false): void {
  statusElement.textContent = message;
  statusElement.dataset.error = error ? "true" : "false";
}

function resetConnection(message: string, reconnecting = false): void {
  connectionAttempt += 1;
  preparingConnection = false;
  secured = false;
  authenticated = false;
  cancelTouch();
  cryptoSession = undefined;
  connectButton.disabled = reconnecting;
  cancelReconnectButton.hidden = !reconnecting;
  socket = undefined;
  closeVideoDecoder(decoder);
  decoder = undefined;
  videoWorker?.postMessage({ type: "reset" });
  remoteDisplay = undefined;
  peerInfo = undefined;
  selectedCodec = undefined;
  supportedCodecs = [];
  decoderConfig = undefined;
  videoDecodeState = initialVideoDecodeState();
  pendingPointerSample = undefined;
  activePointerButton = 0;
  if (pointerAnimationFrame !== undefined) cancelAnimationFrame(pointerAnimationFrame);
  pointerAnimationFrame = undefined;
  lastHostMessageAt = 0;
  renderedFrames = 0;
  receiveMeter = new ReceiveMeter();
  receivedDelaySample = false;
  setConnectionDetails(false);
  latencyReadout.textContent = bitrateReadout.textContent = targetBitrateReadout.textContent = "—";
  updateVideoStats(0, 0);
  lastFrameRenderedAt = 0;
  videoAckPending = false;
  setKeyboardOpen(false);
  decoderRecoveryState = initialDecoderRecoveryState();
  firstDecoderError = "";
  viewerPanel.hidden = true;
  connectPanel.hidden = false;
  viewerStatus.textContent = "";
  if (!reconnecting) {
    nativeSize = false;
    trackpadMode = false;
    viewportOffset = { x: 0, y: 0 };
    updateViewport();
  }
  trackpadPoint = undefined;
  updateTrackpadPointer();
  setStatus(message);
}

function stopReconnect(): void {
  window.clearTimeout(reconnectTimer);
  window.clearTimeout(reconnectExpiry);
  reconnectTimer = reconnectExpiry = undefined;
  reconnectDeadline = 0;
  reconnectDelay = 500;
  resumeDisplay = undefined;
  cancelReconnectButton.hidden = true;
}

function closeConnection(message = t("disconnected"), error = false, announce = false): void {
  cancelTouch();
  stopReconnect();
  resumeToken = "";
  const active = socket;
  if (announce && secured && active?.readyState === WebSocket.OPEN) {
    send(Message.create({ misc: { close_reason: "Browser disconnected" } }));
  }
  socket = undefined;
  if (active && active.readyState < WebSocket.CLOSING) active.close(1000, "client closed");
  resetConnection(message);
  setStatus(message, error);
}

function expireReconnect(): void {
  closeConnection(t("reconnectExpired"), true, true);
}

function scheduleReconnect(delay: number): void {
  if (!reconnectDeadline || socket || preparingConnection) return;
  if (Date.now() >= reconnectDeadline) {
    expireReconnect();
    return;
  }
  window.clearTimeout(reconnectTimer);
  if (document.hidden || !navigator.onLine) return;
  reconnectTimer = window.setTimeout(() => {
    reconnectTimer = undefined;
    if (Date.now() >= reconnectDeadline) {
      expireReconnect();
    } else {
      startConnection("", "", resumeToken);
    }
  }, delay);
}

function beginReconnect(): void {
  cancelTouch();
  const active = socket;
  const first = reconnectDeadline === 0;
  if (first) {
    const display = Number(displaySelect.value);
    resumeDisplay = peerInfo?.displays[display] ? display : undefined;
    reconnectDeadline = Date.now() + RECONNECT_WINDOW;
    reconnectExpiry = window.setTimeout(expireReconnect, RECONNECT_WINDOW);
  }
  resetConnection(t("reconnecting"), true);
  if (active && active.readyState < WebSocket.CLOSING) active.close(1000, "transport replaced");
  scheduleReconnect(first ? 0 : reconnectDelay);
  if (!first) reconnectDelay = Math.min(4_000, reconnectDelay * 2);
}

function updateViewport(): void {
  nativeSizeButton.setAttribute("aria-pressed", String(nativeSize));
  canvas.dataset.native = String(nativeSize);
  if (!nativeSize || !remoteDisplay) {
    canvas.style.width = canvas.style.height = canvas.style.left = canvas.style.top = "";
    nativeSizeHelp.hidden = true;
    updateTrackpadPointer();
    return;
  }
  const bounds = viewport.getBoundingClientRect();
  if (!bounds.width || !bounds.height) return;
  const layout = nativeCanvasLayout(bounds.width, bounds.height, remoteDisplay.width,
    remoteDisplay.height, window.devicePixelRatio, viewportOffset);
  viewportOffset = layout.offset;
  canvas.style.width = `${layout.width}px`;
  canvas.style.height = `${layout.height}px`;
  canvas.style.left = `${layout.left}px`;
  canvas.style.top = `${layout.top}px`;
  nativeSizeHelp.hidden = navigator.maxTouchPoints === 0 ||
    (layout.width <= bounds.width && layout.height <= bounds.height);
  updateTrackpadPointer();
}

function panViewport(x: number, y: number): void {
  viewportOffset = { x: viewportOffset.x + x, y: viewportOffset.y + y };
  updateViewport();
}

function sendRaw(payload: Uint8Array): void {
  if (!socket || socket.readyState !== WebSocket.OPEN) throw new Error("连接已经关闭");
  socket.send(payload);
}

function send(message: Message): void {
  if (!cryptoSession || !secured) throw new Error("安全通道尚未建立");
  sendRaw(cryptoSession.encrypt(message));
}

function currentModifiers(
  event: Pick<KeyboardEvent, "altKey" | "ctrlKey" | "shiftKey" | "metaKey">,
): ControlKey[] {
  const modifiers: ControlKey[] = [];
  if (event.altKey) modifiers.push(ControlKey.Alt);
  if (event.ctrlKey) modifiers.push(ControlKey.Control);
  if (event.shiftKey) modifiers.push(ControlKey.Shift);
  if (event.metaKey) modifiers.push(ControlKey.Meta);
  return modifiers;
}

const controlKeys: Record<string, ControlKey> = {
  Alt: ControlKey.Alt,
  Backspace: ControlKey.Backspace,
  CapsLock: ControlKey.CapsLock,
  Control: ControlKey.Control,
  Delete: ControlKey.Delete,
  ArrowDown: ControlKey.DownArrow,
  End: ControlKey.End,
  Escape: ControlKey.Escape,
  Home: ControlKey.Home,
  ArrowLeft: ControlKey.LeftArrow,
  Meta: ControlKey.Meta,
  PageDown: ControlKey.PageDown,
  PageUp: ControlKey.PageUp,
  Enter: ControlKey.Return,
  ArrowRight: ControlKey.RightArrow,
  Shift: ControlKey.Shift,
  " ": ControlKey.Space,
  Tab: ControlKey.Tab,
  ArrowUp: ControlKey.UpArrow,
  Insert: ControlKey.Insert,
};
for (let index = 1; index <= 12; index += 1) {
  controlKeys[`F${index}`] = ControlKey[`F${index}` as keyof typeof ControlKey] as ControlKey;
}

function sendKey(event: KeyboardEvent, release = false): void {
  if (!canControl()) return;
  const controlKey = controlKeys[event.key];
  if (release && controlKey === undefined) return;
  const keyEvent: Partial<KeyEvent> = {
    down: !release,
    press: !release,
    modifiers: currentModifiers(event),
    mode: KeyboardMode.Legacy,
  };
  if (controlKey !== undefined) {
    keyEvent.control_key = controlKey;
  } else {
    const codePoint = Array.from(event.key)[0]?.codePointAt(0);
    if (codePoint === undefined || event.key.length > 2) return;
    keyEvent.unicode = codePoint;
  }
  event.preventDefault();
  send(Message.create({ key_event: keyEvent }));
}

function sendText(value: string): void {
  if (!canControl() || !value) return;
  for (const character of Array.from(value)) {
    const codePoint = character.codePointAt(0);
    if (codePoint === undefined) continue;
    send(
      Message.create({
        key_event: {
          down: false,
          press: true,
          modifiers: [],
          mode: KeyboardMode.Legacy,
          unicode: codePoint,
        },
      }),
    );
  }
}

function canvasCoordinates(event: Pick<PointerSample, "clientX" | "clientY">): { x: number; y: number } {
  if (!remoteDisplay) return { x: 0, y: 0 };
  const bounds = canvas.getBoundingClientRect();
  return mapCanvasPoint(
    event.clientX - bounds.left,
    event.clientY - bounds.top,
    bounds.width,
    bounds.height,
    remoteDisplay.width,
    remoteDisplay.height,
    remoteDisplay.x,
    remoteDisplay.y,
  );
}

function sendMouse(event: PointerSample, type: number): void {
  const point = canvasCoordinates(event);
  if (sendMouseAt(point, type, event.button, event.buttons, currentModifiers(event)) && trackpadMode) {
    trackpadPoint = point;
    updateTrackpadPointer();
  }
}

function sendMouseAt(point: TouchPoint, type: number, button: number, buttons: number, modifiers: ControlKey[]): boolean {
  if (!canControl() || (type !== 2 && displaySelect.value !== String(peerInfo?.current_display))) return false;
  send(
    Message.create({
      mouse_event: {
        mask: mouseMask(type, button, buttons),
        x: Math.round(point.x),
        y: Math.round(point.y),
        modifiers,
      },
    }),
  );
  return true;
}

function canControl(): boolean {
  return authenticated && socket?.readyState === WebSocket.OPEN &&
    serverInfo.permission_profile !== "view-only";
}

function sendScroll(x: number, y: number, modifiers: ControlKey[], trackpad = false): void {
  if (canControl()) send(Message.create({
    mouse_event: { mask: trackpad ? 4 : 3, x: Math.round(x), y: Math.round(y), modifiers },
  }));
}

function sendTouch(action: TouchAction): void {
  if (action.type === "wheel") {
    if (nativeSize) panViewport(action.x, action.y);
    else sendScroll(action.x, action.y, [], appleBrowser && peerInfo?.platform === "Mac OS");
    return;
  }
  if (action.type === "relative" || action.type === "cursor-button") {
    const area = currentTrackpadArea();
    if (!area || !canControl()) return;
    if (action.type === "relative") {
      const point = area.move(trackpadPoint, action.x, action.y);
      if (sendMouseAt(point, 0, 0, action.dragging ? 1 : 0, [])) trackpadPoint = point;
    } else {
      const point = area.move(trackpadPoint, 0, 0);
      if (action.down && !sendMouseAt(point, 0, action.button, 0, [])) return;
      if (sendMouseAt(trackpadPoint && !action.down ? trackpadPoint : point, action.down ? 1 : 2, action.button, 0, [])) {
        trackpadPoint = point;
      }
    }
    updateTrackpadPointer();
    return;
  }
  const sample = {
    clientX: action.point.x, clientY: action.point.y, button: action.button,
    buttons: action.type === "move" ? 1 : 0,
    altKey: false, ctrlKey: false, shiftKey: false, metaKey: false,
  };
  if (action.type === "down") sendMouse(sample, 0);
  sendMouse(sample, action.type === "down" ? 1 : action.type === "up" ? 2 : 0);
}

const touch = new TouchControls(sendTouch);
const trackpadTouch = new TouchControls(sendTouch, true);

function cancelTouch(): void {
  touch.cancel();
  trackpadTouch.cancel();
}

function currentTrackpadArea() {
  if (!remoteDisplay) return undefined;
  const bounds = canvas.getBoundingClientRect();
  return bounds.width > 0 && bounds.height > 0
    ? trackpadArea(bounds, viewport.getBoundingClientRect(), remoteDisplay) : undefined;
}

function updateTrackpadPointer(): void {
  trackpadButton.setAttribute("aria-pressed", String(trackpadMode));
  trackpadHelp.hidden = !trackpadMode;
  const area = trackpadMode && authenticated ? currentTrackpadArea() : undefined;
  trackpadPointer.hidden = !area;
  if (area) {
    const point = area.toViewport(trackpadPoint ?? area.move(undefined, 0, 0));
    trackpadPointer.style.left = `${point.x}px`;
    trackpadPointer.style.top = `${point.y}px`;
  }
}

function rememberPreferences(): void {
  if (authenticated && hostFingerprint) saveViewerPreferences(viewerStorage, hostFingerprint, preferences);
}

function renderShortcutButtons(): void {
  const visible = activeShortcuts(peerInfo?.platform ?? "", preferences.shortcuts);
  shortcutButtons.replaceChildren(...visible.map(({ id, label }) => {
    const button = document.createElement("button");
    button.type = "button";
    button.dataset.shortcut = id;
    button.textContent = label;
    return button;
  }));
}

function renderShortcuts(): void {
  renderShortcutButtons();
  const platform = peerInfo?.platform ?? "";
  const visible = activeShortcuts(platform, preferences.shortcuts);
  shortcutChoices.replaceChildren(...availableShortcuts(platform).map(({ id, label }) => {
    const input = document.createElement("input");
    input.type = "checkbox";
    input.value = id;
    input.checked = visible.some((shortcut) => shortcut.id === id);
    const choice = document.createElement("label");
    choice.append(input, label);
    return choice;
  }));
}

function setConnectionDetails(open: boolean): void {
  connectionDetails.hidden = !open;
  connectionStats.setAttribute("aria-expanded", String(open));
}

function updateVideoStats(fps: number, dropped: number): void {
  const codec = selectedCodec?.protocol.toUpperCase();
  connectionStats.textContent = codec ? `${fps} FPS · ${codec}` : `${fps} FPS`;
  droppedReadout.textContent = String(dropped);
}

function measureBitrate(bytes: number): void {
  const bitrate = receiveMeter.sample(bytes, performance.now());
  if (bitrate !== undefined) bitrateReadout.textContent = `${bitrate} kb/s`;
}

function setKeyboardOpen(open: boolean): void {
  keyboardPanel.hidden = !open;
  keyboardButton.setAttribute("aria-expanded", String(open));
}

function pointerSample(event: PointerEvent): PointerSample {
  return {
    clientX: event.clientX,
    clientY: event.clientY,
    button: event.button,
    buttons: event.buttons,
    altKey: event.altKey,
    ctrlKey: event.ctrlKey,
    shiftKey: event.shiftKey,
    metaKey: event.metaKey,
  };
}

function queuePointerMove(event: PointerEvent): void {
  pendingPointerSample = coalescePointerSample(pendingPointerSample, pointerSample(event));
  if (pointerAnimationFrame !== undefined) return;
  pointerAnimationFrame = requestAnimationFrame(() => {
    pointerAnimationFrame = undefined;
    const sample = pendingPointerSample;
    pendingPointerSample = undefined;
    if (sample) sendMouse(sample, 0);
  });
}

function sendVideoAck(): void {
  if (!authenticated) return;
  try {
    send(Message.create({ misc: { video_received: true } }));
  } catch {
    // A close event can race the decoder's final output callback.
  }
}

function decoderErrorMessage(message: string, mode: "worker" | "main"): string {
  const codec = selectedCodec?.codec ?? "unknown";
  const dimensions = remoteDisplay ? `${remoteDisplay.width}x${remoteDisplay.height}` : "unknown";
  return `${message} [codec=${codec}, size=${dimensions}, mode=${mode}]`;
}

function recoverDecoder(message: string, mode: "worker" | "main"): void {
  const detailed = decoderErrorMessage(message, mode);
  if (!firstDecoderError) firstDecoderError = detailed;
  const recovery = requestDecoderRecovery(decoderRecoveryState);
  decoderRecoveryState = recovery.state;
  if (!recovery.shouldRetry || !peerInfo) {
    const history = firstDecoderError === detailed ? detailed : `${firstDecoderError}; retry: ${detailed}`;
    closeConnection(`${t("decoderFailed")}: ${history}`);
    return;
  }
  viewerStatus.textContent = `${t("decoderRecovering")}: ${detailed}`;
  try {
    configureDecoder(peerInfo, true);
    send(Message.create({ misc: { refresh_video: true } }));
    sendVideoAck();
  } catch (error) {
    const recoveryError = error instanceof Error ? error.message : t("unknownError");
    closeConnection(`${t("decoderFailed")}: ${firstDecoderError}; recovery: ${recoveryError}`);
  }
}

function configureVideoWorker(codec: SelectedVideoCodec, display: DisplayInfo): boolean {
  if (
    appleBrowser ||
    !serverInfo.video_worker_url ||
    typeof canvas.transferControlToOffscreen !== "function" ||
    typeof Worker === "undefined"
  ) {
    return false;
  }
  let transferredCanvas: OffscreenCanvas | undefined;
  if (!videoWorker) {
    transferredCanvas = canvas.transferControlToOffscreen();
    canvasTransferred = true;
    videoWorker = new Worker(serverInfo.video_worker_url, { type: "module" });
    videoWorker.addEventListener("message", (event: MessageEvent<{
      type: "ack" | "stats" | "error";
      fps?: number;
      droppedFrames?: number;
      message?: string;
    }>) => {
      if (event.data.type === "ack") {
        sendVideoAck();
      } else if (event.data.type === "stats") {
        if (authenticated) updateVideoStats(event.data.fps ?? 0, event.data.droppedFrames ?? 0);
      } else {
        recoverDecoder(event.data.message ?? t("unknownError"), "worker");
      }
    });
    videoWorker.addEventListener("error", () => recoverDecoder(t("unknownError"), "worker"));
  }
  const message = {
    type: "initialize",
    canvas: transferredCanvas,
    codec: codec.codec,
    protocol: codec.protocol,
    width: display.width,
    height: display.height,
  };
  if (transferredCanvas) {
    videoWorker.postMessage(message, [transferredCanvas]);
  } else {
    videoWorker.postMessage(message);
  }
  return true;
}

function encodedFrames(frame: NonNullable<Message["video_frame"]>) {
  return frame.vp9s?.frames ?? frame.h264s?.frames ?? frame.av1s?.frames ?? [];
}

function videoFrameTransferables(frame: NonNullable<Message["video_frame"]>): Transferable[] {
  const buffers = new Set<ArrayBuffer>();
  for (const encoded of encodedFrames(frame)) {
    if (encoded.data.buffer instanceof ArrayBuffer) buffers.add(encoded.data.buffer);
  }
  return [...buffers];
}

function configureDecoder(peer: PeerInfo, recovering = false): void {
  if (!selectedCodec) throw new Error(t("noCodec"));
  const codec = selectedCodec;
  if (peerInfo && peerInfo.current_display !== peer.current_display) {
    cancelTouch();
    trackpadPoint = undefined;
    viewportOffset = { x: 0, y: 0 };
  }
  peerInfo = peer;
  const display = peer.displays[peer.current_display] ?? peer.displays[0];
  if (!display) throw new Error(t("noDisplay"));
  if (!recovering) {
    decoderRecoveryState = initialDecoderRecoveryState();
    firstDecoderError = "";
  }
  remoteDisplay = display;
  updateViewport();
  if (!canvasTransferred) {
    canvas.width = display.width;
    canvas.height = display.height;
  }
  closeVideoDecoder(decoder);
  decoder = undefined;
  videoAckPending = false;
  videoDecodeState = initialVideoDecodeState(codec.protocol);
  updateVideoStats(0, 0);
  if (!configureVideoWorker(codec, display)) {
  const context = canvas.getContext("2d", { alpha: false });
  if (!context) throw new Error(t("canvasUnavailable"));
  decoder = new VideoDecoder({
    output: (frame) => {
      context.drawImage(frame, 0, 0, canvas.width, canvas.height);
      frame.close();
      renderedFrames += 1;
      const now = performance.now();
      if (lastFrameRenderedAt === 0) lastFrameRenderedAt = now;
      if (now - lastFrameRenderedAt >= 1_000) {
        const fps = Math.round((renderedFrames * 1_000) / (now - lastFrameRenderedAt));
        renderedFrames = 0;
        lastFrameRenderedAt = now;
        updateVideoStats(fps, videoDecodeState.droppedFrames);
      }
      if (videoAckPending && authenticated) {
        videoAckPending = false;
        sendVideoAck();
      }
    },
    error: (error) => recoverDecoder(error.message, "main"),
  });
  decoderConfig = {
    codec: codec.codec,
    codedWidth: display.width,
    codedHeight: display.height,
    optimizeForLatency: true,
    hardwareAcceleration: "prefer-hardware",
  };
  decoder.configure(decoderConfig);
  }
  displaySelect.replaceChildren(
    ...peer.displays.map((item, index) => {
      const option = document.createElement("option");
      option.value = index.toString();
      option.textContent = `${t("display")} ${index + 1} · ${item.width}×${item.height}`;
      option.selected = item === display;
      return option;
    }),
  );
  displaySelect.hidden = peer.displays.length <= 1;
  viewerStatus.textContent = `${peer.hostname || serverInfo.device_name} · ${display.width}×${display.height}`;
}

function authenticate({ username, password, token, identity }: Credentials): void {
  if (!selectedCodec || !cryptoSession) throw new Error(t("noCodec"));
  const prefer =
    selectedCodec.protocol === "h264"
      ? SupportedDecoding_PreferCodec.H264
      : selectedCodec.protocol === "av1"
        ? SupportedDecoding_PreferCodec.AV1
        : SupportedDecoding_PreferCodec.VP9;
  const passwordBytes = encoder.encode(password);
  try {
    send(
      Message.create({
        login_request: {
          my_id: cryptoSession?.clientIdentifier() ?? "web",
          my_name:
            (appleBrowser && navigator.maxTouchPoints > 1 ? "iPad / iPhone" : "") ||
            (navigator as Navigator & { userAgentData?: { platform?: string } }).userAgentData
              ?.platform || navigator.platform || "Browser",
          my_platform: "Web",
          version: serverInfo.version,
          video_ack_required: true,
          session_id: 0n,
          lan_login: {
            access_username: username,
            access_password: passwordBytes,
            credential_revision_hint: 0n,
            web_public_key: identity.publicKey,
            web_connection_proof: cryptoSession.proveBrowserIdentity(identity),
            web_resume_token: token,
          },
          option: {
            disable_audio: OptionMessage_BoolOption.Yes,
            disable_clipboard: OptionMessage_BoolOption.Yes,
            show_remote_cursor: OptionMessage_BoolOption.No,
            supported_decoding: {
              ability_vp9: supportedCodecs.some((codec) => codec.protocol === "vp9") ? 1 : 0,
              ability_h264: supportedCodecs.some((codec) => codec.protocol === "h264") ? 1 : 0,
              ability_av1: supportedCodecs.some((codec) => codec.protocol === "av1") ? 1 : 0,
              prefer,
            },
          },
        },
      }),
    );
  } finally {
    passwordBytes.fill(0);
  }
}

async function handleMessage(payload: Uint8Array, credentials: Credentials, attempt: number): Promise<void> {
  if (!cryptoSession) throw new Error("连接状态无效");
  if (!secured) {
    const message = Message.decode(payload);
    if (!message.lan_server_hello) throw new Error("服务器没有返回 LAN 安全握手");
    const result = await cryptoSession.acceptServerHello(message.lan_server_hello);
    if (attempt !== connectionAttempt) return;
    const verifiedFingerprint = normalizeFingerprint(result.fingerprint);
    if (verifiedFingerprint !== normalizeFingerprint(serverInfo.fingerprint)) {
      throw new Error("网页公布的设备指纹与握手签名不一致");
    }
    hostFingerprint = verifiedFingerprint;
    sendRaw(result.keyMessage);
    secured = true;
    if (!reconnectDeadline) setStatus(t("secureChannel"));
    try {
      authenticate(credentials);
    } finally {
      credentials.password = "";
      credentials.token = "";
      credentials.identity.privateKey.fill(0);
    }
    return;
  }

  const message = cryptoSession.decrypt(payload);
  if (message.login_response) {
    const code = message.login_response.web_approval_code;
    if (/^\d{6}$/.test(code)) {
      setStatus(t("waitingHostApproval").replace("{code}", code));
      return;
    }
    if (message.login_response.error) {
      const retry = message.login_response.retry_after_seconds;
      const error = message.login_response.error;
      const detail = error === "Username or password is incorrect" ? t("invalidCredentials")
        : error === "Browser request was declined or expired on the host" ? t("approvalExpired")
        : error === "Browser session can no longer be resumed" ? t("reconnectExpired") : error;
      throw new Error(`${detail}${retry ? ` (${retry}s)` : ""}`);
    }
    if (!message.login_response.peer_info) throw new Error("服务器没有返回桌面信息");
    if (reconnectDeadline && Date.now() >= reconnectDeadline) {
      expireReconnect();
      return;
    }
    const peer = message.login_response.peer_info;
    const resuming = reconnectDeadline !== 0;
    if (!resuming) {
      preferences = loadViewerPreferences(viewerStorage, hostFingerprint);
      nativeSize = preferences.nativeSize;
      qualitySelect.value = String(preferences.quality);
    }
    const displayToRestore = resuming ? resumeDisplay : preferredDisplay(peer.displays, preferences.display);
    stopReconnect();
    const token = message.login_response.web_resume_token;
    resumeToken = /^[0-9a-f]{64}$/.test(token) ? token : "";
    configureDecoder(peer);
    authenticated = true;
    connectPanel.hidden = true;
    viewerPanel.hidden = false;
    updateViewport();
    renderShortcuts();
    if (displayToRestore !== undefined && displayToRestore !== peerInfo?.current_display) {
      requestDisplay(displayToRestore);
    }
    sendQuality();
    canvas.focus();
    setStatus(t("connected"));
  }
  if (message.peer_info) configureDecoder(message.peer_info);
  const displayChange = message.misc?.switch_display;
  if (displayChange && peerInfo && displayChange.width > 0 && displayChange.height > 0) {
    const displays = [...peerInfo.displays];
    const display = displays[displayChange.display];
    if (display) {
      displays[displayChange.display] = {
        ...display,
        x: displayChange.x,
        y: displayChange.y,
        width: displayChange.width,
        height: displayChange.height,
        cursor_embedded: displayChange.cursor_embedded,
      };
      configureDecoder({ ...peerInfo, displays, current_display: displayChange.display });
    }
  }
  if (message.video_frame) {
    const incoming = videoCodec(message.video_frame);
    if (!incoming) throw new Error(t("codecUnsupported"));
    measureBitrate(encodedFrames(message.video_frame).reduce((total, frame) => total + frame.data.byteLength, 0));
    if (incoming !== selectedCodec?.protocol && peerInfo) {
      const codec = supportedCodecs.find((candidate) => candidate.protocol === incoming);
      if (!codec) throw new Error(t("codecUnsupported"));
      selectedCodec = codec;
      configureDecoder(peerInfo);
      send(Message.create({ misc: { refresh_video: true } }));
    }
    if (videoWorker) {
      videoWorker.postMessage(
        { type: "frame", frame: message.video_frame },
        videoFrameTransferables(message.video_frame),
      );
    } else if (decoder && decoderConfig) {
      const previousDropped = videoDecodeState.droppedFrames;
      videoDecodeState = decodeVideoBatch(resettableVideoDecoder(decoder, decoderConfig), message.video_frame, videoDecodeState);
      if (
        videoDecodeState.awaitingKeyFrame ||
        videoDecodeState.droppedFrames > previousDropped
      ) {
        sendVideoAck();
      } else {
        videoAckPending = true;
      }
    } else {
      sendVideoAck();
    }
  }
  if (message.test_delay && !message.test_delay.from_client) {
    send(Message.create({ test_delay: message.test_delay }));
    if (authenticated) {
      const { last_delay, target_bitrate } = message.test_delay;
      if (receivedDelaySample || last_delay > 0) latencyReadout.textContent = `${last_delay} ms`;
      receivedDelaySample = true;
      targetBitrateReadout.textContent = target_bitrate > 0 ? `${target_bitrate} kb/s` : "—";
      measureBitrate(0);
    }
  }
  if (message.misc?.close_reason) closeConnection(message.misc.close_reason);
  if (message.message_box?.text) viewerStatus.textContent = message.message_box.text;
}

function startConnection(username: string, password: string, token = ""): void {
  const attempt = ++connectionAttempt;
  preparingConnection = true;
  void connect(username, password, token, attempt).catch((error: unknown) => {
    if (attempt !== connectionAttempt) return;
    closeConnection(error instanceof Error ? error.message : t("connectionFailed"), true);
  });
}

async function connect(username: string, password: string, token: string, attempt: number): Promise<void> {
  if (!("VideoDecoder" in window) || !("EncodedVideoChunk" in window)) {
    throw new Error(t("webCodecsUnsupported"));
  }
  const codecs = await supportedVideoCodecs(async (codec) => {
    try {
      const result = await VideoDecoder.isConfigSupported({
        codec,
        codedWidth: 1920,
        codedHeight: 1080,
        optimizeForLatency: true,
      });
      return result.supported === true;
    } catch {
      return false;
    }
  }, appleBrowser);
  if (attempt !== connectionAttempt) return;
  if (!codecs.length) {
    throw new Error(t("codecUnsupported"));
  }
  let identity: BrowserIdentity;
  try {
    identity = await loadBrowserIdentity();
  } catch {
    throw new Error(t("identityStorageUnavailable"));
  }
  if (attempt !== connectionAttempt) {
    identity.privateKey.fill(0);
    return;
  }
  const session = await LanCryptoSession.create();
  if (attempt !== connectionAttempt) {
    identity.privateKey.fill(0);
    return;
  }
  const scheme = location.protocol === "https:" ? "wss:" : "ws:";
  const nextSocket = new WebSocket(`${scheme}//${location.host}/ws`);
  const credentials: Credentials = { username, password, token, identity };
  let receiveQueue = Promise.resolve();
  let networkFailed = false;
  preparingConnection = false;
  supportedCodecs = codecs;
  selectedCodec = codecs[0];
  cryptoSession = session;
  nextSocket.binaryType = "arraybuffer";
  socket = nextSocket;

  nextSocket.addEventListener("open", () => {
    if (socket !== nextSocket || !cryptoSession) return;
    if (!reconnectDeadline) setStatus(t("verifyingIdentity"));
    sendRaw(cryptoSession.clientHello());
  });
  nextSocket.addEventListener("message", (event) => {
    if (socket !== nextSocket || !(event.data instanceof ArrayBuffer)) return;
    lastHostMessageAt = Date.now();
    receiveQueue = receiveQueue
      .then(() => {
        if (socket === nextSocket) return handleMessage(new Uint8Array(event.data), credentials, attempt);
      })
      .catch((error: unknown) => {
        if (socket !== nextSocket) return;
        closeConnection(error instanceof Error ? error.message : t("connectionFailed"), true);
      });
  });
  nextSocket.addEventListener("error", () => {
    networkFailed = true;
  });
  nextSocket.addEventListener("close", (event) => {
    credentials.password = "";
    credentials.token = "";
    credentials.identity.privateKey.fill(0);
    if (socket === nextSocket) {
      if (resumeToken && event.code !== 1000) {
        beginReconnect();
      } else {
        closeConnection(authenticated ? t("remoteDisconnected")
          : networkFailed ? t("networkFailed") : t("connectionClosed"), networkFailed);
      }
    }
  });
}

loginForm.addEventListener("submit", (event) => {
  event.preventDefault();
  const username = usernameInput.value.trim();
  const password = passwordInput.value;
  if (!username || !password) {
    setStatus(t("enterCredentials"), true);
    return;
  }
  if (encoder.encode(password).length > MAX_PASSWORD_LENGTH) {
    setStatus(t("passwordTooLong"), true);
    return;
  }
  connectButton.disabled = true;
  setStatus(t("connecting"));
  passwordInput.value = "";
  startConnection(username, password);
});

disconnectButton.addEventListener("click", () => closeConnection(t("disconnected"), false, true));
cancelReconnectButton.addEventListener("click", () => closeConnection());
window.addEventListener("pagehide", () => closeConnection(t("disconnected"), false, true));
window.addEventListener("online", () => scheduleReconnect(0));
document.addEventListener("visibilitychange", () => {
  if (document.hidden) {
    cancelTouch();
  } else {
    if (reconnectDeadline && Date.now() >= reconnectDeadline) expireReconnect();
    else if (authenticated && resumeToken && Date.now() - lastHostMessageAt > 5_000) beginReconnect();
    else scheduleReconnect(0);
  }
});
nativeSizeButton.addEventListener("click", () => {
  cancelTouch();
  nativeSize = !nativeSize;
  preferences.nativeSize = nativeSize;
  rememberPreferences();
  viewportOffset = { x: 0, y: 0 };
  updateViewport();
  canvas.focus({ preventScroll: true });
});
trackpadButton.addEventListener("click", () => {
  if (!canControl()) return;
  cancelTouch();
  trackpadMode = !trackpadMode;
  trackpadPoint = undefined;
  updateTrackpadPointer();
  canvas.focus({ preventScroll: true });
});
connectionStats.addEventListener("click", () => setConnectionDetails(connectionDetails.hidden));
new ResizeObserver(updateViewport).observe(viewport);
fullscreenButton.hidden = !document.fullscreenEnabled;
fullscreenButton.addEventListener("click", () => {
  const fullscreen = document.fullscreenElement ? document.exitFullscreen() : viewerPanel.requestFullscreen();
  void fullscreen.catch(() => { viewerStatus.textContent = t("fullscreenUnavailable"); });
});
document.addEventListener("fullscreenchange", () => {
  fullscreenButton.textContent = t(document.fullscreenElement ? "exitFullscreen" : "fullscreen");
});
canvas.addEventListener("contextmenu", (event) => event.preventDefault());
canvas.addEventListener("pointermove", (event) => {
  if (event.pointerType !== "touch") queuePointerMove(event);
});
canvas.addEventListener("pointerdown", (event) => {
  if (event.pointerType === "touch") return;
  canvas.focus();
  canvas.setPointerCapture(event.pointerId);
  activePointerButton = event.button;
  const sample = pointerSample(event);
  sendMouse({ ...sample, buttons: 0 }, 0);
  sendMouse(sample, 1);
});
canvas.addEventListener("pointerup", (event) => {
  if (event.pointerType === "touch") return;
  if (canvas.hasPointerCapture(event.pointerId)) canvas.releasePointerCapture(event.pointerId);
  sendMouse(pointerSample(event), 2);
  activePointerButton = 0;
});
canvas.addEventListener("pointercancel", (event) => {
  if (event.pointerType === "touch") return;
  sendMouse({ ...pointerSample(event), button: activePointerButton, buttons: 0 }, 2);
  activePointerButton = 0;
});
for (const phase of ["start", "move", "end", "cancel"] as const) {
  viewport.addEventListener(`touch${phase}`, (event: TouchEvent) => {
    if (!canControl() && !(authenticated && nativeSize)) return;
    event.preventDefault();
    const points = Array.from(event.touches)
      .filter((point) => viewport.contains(point.target as Node))
      .map((point) => ({ x: point.clientX, y: point.clientY }));
    (trackpadMode ? trackpadTouch : touch).update(points, phase, event.timeStamp);
  }, { passive: false });
}
window.addEventListener("blur", cancelTouch);
canvas.addEventListener(
  "wheel",
  (event) => {
    if (!authenticated || (!nativeSize && !canControl())) return;
    event.preventDefault();
    if (nativeSize) panViewport(event.deltaX, event.deltaY);
    else sendScroll(event.deltaX, event.deltaY, currentModifiers(event));
  },
  { passive: false },
);
canvas.addEventListener("keydown", (event) => sendKey(event));
canvas.addEventListener("keyup", (event) => sendKey(event, true));
keyboardButton.addEventListener("click", () => {
  const open = keyboardPanel.hidden;
  setKeyboardOpen(open);
  if (open) textInput.focus();
  else canvas.focus();
});
keyboardPanel.addEventListener("click", (event) => {
  const button = (event.target as HTMLElement).closest<HTMLButtonElement>("button[data-key]");
  const key = button?.dataset.key;
  if (!key || !canControl()) return;
  send(Message.create({ key_event: {
    press: true, control_key: controlKeys[key], mode: KeyboardMode.Legacy,
  } }));
});
shortcutButtons.addEventListener("click", (event) => {
  const button = (event.target as HTMLElement).closest<HTMLButtonElement>("button[data-shortcut]");
  const shortcut = activeShortcuts(peerInfo?.platform ?? "", preferences.shortcuts)
    .find((item) => item.id === button?.dataset.shortcut);
  if (!shortcut || !canControl()) return;
  send(Message.create({ key_event: shortcutKeyEvent(shortcut) }));
  canvas.focus({ preventScroll: true });
});
shortcutChoices.addEventListener("change", () => {
  preferences.shortcuts = [...shortcutChoices.querySelectorAll<HTMLInputElement>("input:checked")]
    .map((choice) => choice.value);
  rememberPreferences();
  renderShortcutButtons();
});
sendTextButton.addEventListener("click", () => {
  sendText(textInput.value);
  textInput.value = "";
  textInput.blur();
  canvas.focus();
});
textInput.addEventListener("keydown", (event) => {
  if (event.key === "Enter" && !event.isComposing && event.keyCode !== 229) {
    event.preventDefault();
    sendTextButton.click();
  }
});
function requestDisplay(display: number): void {
  if (!authenticated || socket?.readyState !== WebSocket.OPEN || !peerInfo?.displays[display]) return;
  cancelTouch();
  displaySelect.value = String(display);
  send(Message.create({ misc: { switch_display: { display } } }));
}
displaySelect.addEventListener("change", () => {
  const index = Number(displaySelect.value);
  const display = peerInfo?.displays[index];
  if (!display || !authenticated) return;
  const { name, x, y } = display;
  preferences.display = { name, x, y };
  rememberPreferences();
  requestDisplay(index);
});

function sendQuality(): void {
  if (!authenticated || socket?.readyState !== WebSocket.OPEN) return;
  const quality = Number(qualitySelect.value) as ImageQuality;
  send(Message.create({ misc: { option: { image_quality: quality } } }));
}
qualitySelect.addEventListener("change", () => {
  const quality = Number(qualitySelect.value);
  if (quality !== ImageQuality.Low && quality !== ImageQuality.Balanced && quality !== ImageQuality.Best) return;
  preferences.quality = quality;
  rememberPreferences();
  sendQuality();
});
void fetch("/api/info", { cache: "no-store", credentials: "same-origin" })
  .then(async (response) => {
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    serverInfo = (await response.json()) as ServerInfo;
    deviceName.textContent = serverInfo.device_name;
    fingerprintElement.textContent = serverInfo.fingerprint.match(/.{1,4}/g)?.join(" ") ?? serverInfo.fingerprint;
    if (serverInfo.certificate_mode === "local-ca" && serverInfo.ca_certificate_url) {
      trustPanel.hidden = false;
      caCertificateLink.href = serverInfo.ca_certificate_url;
    }
    const viewOnly = serverInfo.permission_profile === "view-only";
    keyboardButton.hidden = viewOnly;
    trackpadButton.hidden = viewOnly || navigator.maxTouchPoints === 0;
    canvas.dataset.viewOnly = viewOnly ? "true" : "false";
    connectButton.disabled = false;
    setStatus(serverInfo.secure ? t("httpsEnabled") : t("insecureHttp"), !serverInfo.secure);
  })
  .catch((error: unknown) => {
    connectButton.disabled = true;
    setStatus(
      `${t("cannotReadDeviceInfo")}: ${error instanceof Error ? error.message : t("unknownError")}`,
      true,
    );
  });
