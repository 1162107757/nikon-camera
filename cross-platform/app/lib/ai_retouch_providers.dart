/// Only provider metadata is built in. Keys and account preferences live in
/// AiServiceStore, never in recipes or in the public catalogue.
enum AiProvider {
  doubao(
    '火山方舟 · 豆包',
    'https://ark.cn-beijing.volces.com/api/v3',
    colorModels: {
      'doubao-seed-2-0-lite-260428': 'Seed 2.0 Lite',
      'doubao-seed-2-1-pro-260628': 'Seed 2.1 Pro',
    },
    imageModels: {
      'doubao-seedream-5-0-flash-260915': 'Seedream 5.0 Flash',
      'doubao-seedream-5-0-pro-260628': 'Seedream 5.0 Pro',
    },
  ),
  aliyun(
    '阿里云百炼 · 千问',
    'https://dashscope.aliyuncs.com/compatible-mode/v1',
    colorModels: {
      'qwen3-vl-plus': 'Qwen3 VL Plus',
      'qwen3-vl-flash': 'Qwen3 VL Flash',
    },
    imageModels: {
      'qwen-image-2.1-turbo': 'Qwen Image 2.1 Turbo',
      'qwen-image-3.0': 'Qwen Image 3.0',
    },
  ),
  openai(
    'OpenAI · ChatGPT 图像',
    'https://api.openai.com/v1',
    colorModels: {'gpt-5.4-mini': 'GPT-5.4 mini', 'gpt-5.5': 'GPT-5.5'},
    imageModels: {
      'gpt-image-2.6-flare': 'GPT Image 2.6 Flare',
      'gpt-image-2.6-sunburst': 'GPT Image 2.6 Sunburst',
    },
  ),
  gemini(
    'Google Gemini',
    'https://generativelanguage.googleapis.com/v1beta',
    colorModels: {
      'gemini-3.1-flash-lite': 'Gemini 3.1 Flash Lite',
      'gemini-3.6-flash': 'Gemini 3.6 Flash',
    },
    imageModels: {
      'gemini-3.1-flash-image': 'Nano Banana 2',
      'gemini-3-pro-image': 'Nano Banana Pro',
    },
  ),
  custom('自定义', '');

  const AiProvider(
    this.label,
    this.baseUrl, {
    this.colorModels = const {},
    this.imageModels = const {},
  });
  final String label, baseUrl;
  final Map<String, String> colorModels, imageModels;
}
