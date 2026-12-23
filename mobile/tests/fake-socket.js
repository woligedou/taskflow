export class FakeSocketTask {
  constructor(url) {
    this.url = url;
    this.sent = [];
    this.closeCalls = [];
    this.handlers = {};
  }

  onOpen(callback) {
    this.handlers.open = callback;
  }

  onMessage(callback) {
    this.handlers.message = callback;
  }

  onClose(callback) {
    this.handlers.close = callback;
  }

  onError(callback) {
    this.handlers.error = callback;
  }

  send(options) {
    this.sent.push(JSON.parse(options.data));
  }

  close(options = {}) {
    this.closeCalls.push(options);
    this.handlers.close?.({ code: options.code ?? 1000 });
  }

  open() {
    this.handlers.open?.({});
  }

  receive(message) {
    this.handlers.message?.({ data: JSON.stringify(message) });
  }

  disconnect() {
    this.handlers.close?.({ code: 1006 });
  }
}
