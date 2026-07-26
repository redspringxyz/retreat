// Answers 200 with the hostname it was reached on, so an enforcement
// transcript shows exactly which name connected. Nothing else: the test domain
// exists to be reachable or not, not to serve content.
export default {
  fetch(request) {
    const { hostname } = new URL(request.url);
    return new Response(`ok ${hostname}\n`, {
      headers: { "content-type": "text/plain" },
    });
  },
};
