export class ReceiveMeter {
  private start: number | undefined;
  private bytes = 0;

  sample(bytes: number, now: number): number | undefined {
    if (this.start === undefined) {
      this.start = now;
    } else if (now - this.start >= 1_000) {
      const bitrate = Math.round(this.bytes * 8 / (now - this.start));
      this.start = now;
      this.bytes = bytes;
      return bitrate;
    }
    this.bytes += bytes;
  }
}
