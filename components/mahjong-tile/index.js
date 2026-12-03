Component({
  options: {
    styleIsolation: 'isolated'
  },
  properties: {
    code: {
      type: Number,
      value: 0
    },
    size: {
      type: String,
      value: 'normal'
    },
    disabled: {
      type: Boolean,
      value: false
    }
  }
});
