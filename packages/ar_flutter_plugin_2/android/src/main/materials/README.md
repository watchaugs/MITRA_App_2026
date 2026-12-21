# MITRA AR materials (Filament)

Sources for the two compiled materials the AR room uses. The `.mat` files here
are not packaged; only the compiled `.filamat` files are.

| Source | Compiled file | What it draws |
|---|---|---|
| `plane_renderer.mat` | `android/app/src/main/assets/materials/plane_renderer.filamat` (the **app** module) | Saffron dots on the floor while it is being found. Same name and parameters as SceneView's own "AR Core Plane Material", so it replaces SceneView's faint grid. It sits in the app module because app assets always win over library assets. |
| `mitra_spotlight.mat` | `packages/ar_flutter_plugin_2/android/src/main/assets/materials/mitra_spotlight.filamat` | The glowing spotlight that shows where the model will be placed. |

## Rebuilding

Use `matc` from **Filament 1.72.1**, the Filament version SceneView 4.30.0 uses.
A material built with another Filament version makes the app crash with
"material version N ≠ runtime M".

```
matc --optimize-size -p mobile -a opengl -a vulkan -o plane_renderer.filamat plane_renderer.mat
matc --optimize-size -p mobile -a opengl -a vulkan -o mitra_spotlight.filamat mitra_spotlight.mat
```

If SceneView is upgraded, rebuild both with the matching `matc`. Its version is
in SceneView's `gradle/libs.versions.toml`, under `filament`.
