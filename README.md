# Reactive ground fog in Defold

This is an implementation of a fog effect that takes inspiration from the mist in *The Legend of Zelda: Ocarina of Time* made with Defold.
The demo uses the Defold Foundation’s Third-Person Playground as a base for character, camera and controls.
Walk through the fog and watch the fog splits apart behind character and leaves a trail where the character walked, curls in the wind, and gradually fills in. 

![The character leaves a trail through the mist](thumbnail.png)

## Run the demo

Open it in Defold and choose **Project → Build**.
Move with WASD, the arrow keys, a gamepad’s left stick or D-pad, or the on-screen joystick.

## Use the fog as a Defold dependency

The library provides a ready-to-use game object for your 3D scene.

### Add the library

1. Open the fog repository’s **Releases** page and copy the link for **Source code (zip)** from the release you want.
2. In your own Defold project, open **game.project**. Under **Project → Dependencies**, click **+**, paste the ZIP URL and save.
3. Choose **Project → Fetch Libraries**.
4. The `fog/` folder should appear in the **Assets** pane. [Defold library manual](https://defold.com/manuals/libraries/)

If you have a local copy of the source and need to use it without a release ZIP, copy the entire [fog folder](../fog) to the root of your project.

### Add fog to a 3D collection

1. Open the collection that contains your 3D scene.
2. Right-click the collection root in **Outline**, choose **Add Game Object File** and select `/fog/fog.go`. This adds an instance with two components, **mesh** and **fog**.
3. Select the new object and set its **Position** accordingly.
3. Expand the instance in **Outline** and select its **fog** script component. In **Properties**, set **Player** to the URL of the game object at the character’s feet, for example `/player/character` in the demo. The fog and the target must be in the same collection world. The fog starts reacting when the target spawns. If you leave **Player** empty, the mist will just drift slowly with the wind.
4. Adjust **Size**.

**Size** uses the fog object’s local units. In the demo scene with one unit per meter, a uniform object **Scale** of `0.01`, the default patch is a 40 × 40 meter footprint and has 47 cm between the outer layers. Adjust **Size Y** to change the layer spacing and keep the middle layer at the object’s height.

#### Custom render scripts

If your project uses a custom render script, draw the `particle` tag after the opaque 3D geometry. Use source alpha and one minus source alpha for blending, with depth testing on and depth writes off for the fog pass. See [demo render pass](../render/custom.render_script).

### Script properties

Set these values in the **Properties** pane of the **fog** script component. Each instance can have its own settings. [Defold script properties manual](https://defold.com/manuals/script-properties/).

| Editor property (Lua name) | Default | What to adjust |
| --- | --- | --- |
| **Player** (`player`) | Empty | Enter the game object URL to make the fog react to its movement. |
| **Size** (`size`) | (4000, 47, 4000) | Set the width in X, the spacing between the outer layers in Y and the depth in Z. |
| **Color** (`color`) | (0.61, 0.76, 0.88) | Set the red, green and blue channels using the X, Y and Z fields, from 0 to 1. |
| **Density** (`density`) | 1.8 | Lower it to see more of the scene through the fog. At 0 the fog is invisible. |
| **Cloud Size** (`cloud_size`) | 1 | Raise it for larger clouds or lower it for finer detail. |
| **Wind Speed** (`wind_speed`) | 1 | Set it to 0 to pause the ambient drift. Use a negative value to reverse it. |
| **Clear Radius** (`clear_radius`) | 20 | Set how wide the opening around the feet is, in local units. At roughly this distance the clearing is half as strong. Set it to 0 to turn off the opening. |
| **Clear Strength** (`clear_strength`) | 1 | Set how much mist clears at the feet, from 0 for none to 1 for the strongest clearing. |
| **Wake Strength** (`wake_strength`) | 1 | Raise it to push more mist aside as the player walks. Set it to 0 to turn off the wake and keep the opening around the feet. |
| **Swirl Strength** (`swirl_strength`) | 1 | Set how much the flow bends the cloud pattern. At 0 the trail can still thin and refill. |
| **Trail Fade Time** (`trail_fade_time`) | 62 | Set how many seconds a fully cleared spot takes to refill on its own. Nearby mist can fill it sooner. At 0 the opening and curls still work, and the fog leaves no lasting density trail. |
| **Interaction Height** (`interaction_height`) | 200 | Set how far above or below the middle layer the feet can stir the mist. At unit scale, the default gives you full interaction within 150 units and fades it out by 200. Scaling the footprint scales this range. |

If the clear hole in the mist follows the character, but the trail behind is faint, try raising **Wake Strength**.
If the fog drifts without any reaction, check **Player** and **Interaction Height**.
To change how player's game object pushes mist or how the eddies behave, look at `WALK` and `EDDY` in [field.lua](../fog/field.lua).

## Learn how it works

Read the details about how the fog works in [the documentation guide](doc/documentation.md).
It covers how to make such an effect step by step with screenshots and short clips along the way.

## License and credits

This project is released under the MIT License. See [LICENSE](LICENSE).

Created by Paweł Jarosz.

- Character model and animations by [Mesh2Motion](https://mesh2motion.org/)
- 3D models by [KayKit](https://kaylousberg.itch.io/)
- Textures by [Kenney](https://kenney.nl/)
- Sounds by [Samuel T.W. Neville](https://www.stwnsounds.com/)
