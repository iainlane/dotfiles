export default {
  fetch(request, env) {
    return env.COUNTER_SERVICE.fetch(request);
  },
};
