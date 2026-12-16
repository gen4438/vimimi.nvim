# Languages

Set `language` to the language you speak. The default is `en-US`.

```lua
opts = { language = "ja-JP" }
```

What you can choose depends on the backend.

## macOS (yap)

The region is required: `en-US` works, `en` does not.

| Language | Codes |
|---|---|
| English | `en-US` `en-GB` `en-AU` `en-CA` `en-IE` `en-IN` `en-NZ` `en-SG` `en-ZA` |
| Japanese | `ja-JP` |
| Chinese | `zh-CN` `zh-TW` `zh-HK`, Cantonese `yue-CN` |
| Korean | `ko-KR` |
| French | `fr-FR` `fr-BE` `fr-CA` `fr-CH` |
| German | `de-DE` `de-AT` `de-CH` |
| Spanish | `es-ES` `es-MX` `es-US` `es-CL` |
| Italian | `it-IT` `it-CH` |
| Portuguese | `pt-BR` `pt-PT` |
| Languages of India | `hi-IN` `bn-IN` `gu-IN` `kn-IN` `ks-IN` `mai-IN` `ml-IN` `mr-IN` `ne-IN` `or-IN` `pa-IN` `ta-IN` `te-IN` `ur-IN` |

This is what macOS 27.2 reports; other versions can differ. macOS downloads the speech model the first time you use
a language, so the first start takes longer.

## Windows and Linux (whisper)

Whisper knows about 100 languages, including all of the above except `ks`, `mai` and `or`. The region is ignored, so `en-US` and `en` are the same.

- `auto` detects the language. Set the language if you know it: detection can be wrong for short phrases.
- All codes are in [`g_lang` in whisper.cpp](https://github.com/ggml-org/whisper.cpp/blob/v1.9.6/src/whisper.cpp).
- Models with `.en` in their name understand English only. The default model understands all languages.

## Switching with a key

A change applies the next time dictation starts.

```lua
vim.keymap.set("n", "<leader>vl", function()
  local vimimi = require("vimimi")
  local language = vimimi.config.language == "en-US" and "ja-JP" or "en-US"
  vimimi.setup({ language = language })
  vim.notify("Dictation language: " .. language)
end, { desc = "Dictation: switch language" })
```

One session uses one language. Speaking English to the Japanese recognizer, or the other way around, gives poor results.
