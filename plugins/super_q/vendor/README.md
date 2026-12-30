# Three.js

`three.min.js.deflate` is the raw-DEFLATE (level 9) form of the Three.js r187
UMD bundle used by Super Q. The plug-in resource handler serves it as
`vendor/three.min.js`. Its license is in `THREE-LICENSE.txt`.

Safari 15.6's JavaScriptCore (macOS 12.7) cannot parse class static
initialization blocks. The bundle used six of them only to set prototype
feature flags. They were rewritten one for one as equivalent private static
fields:

```js
// before
static{this.prototype.isVector2=!0}
// after
static #lt_isVector2=this.prototype.isVector2=!0;
```

The six flags are `isVector2`, `isVector3`, `isMatrix2`, `isMatrix3`,
`isMatrix4` and `isVector4`.

Upstream bundle SHA-256
`b8e0d09e1809aa95bec43a5d56e38e374e0031bfdcba7108e6e5cb91f223c0de`
(749,778 bytes); patched bundle SHA-256
`7e47e9d96eb34eaf28bcc9dcb50e6b633978dc7d13f05e1092af9226ddb2af37`
(749,862 bytes). The raw-DEFLATE files are 183,148 and 189,944 bytes
respectively. To regenerate, decompress with `zlib.decompress(data, -15)`,
apply the six replacements, and recompress with
`zlib.compress(data, 9)[2:-4]`.
