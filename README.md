# soundza for Godot

Search, listen to and add free sound effects and music from
[soundza](https://soundza.com) without leaving the Godot editor. You can start
without an account.

It works with Godot 4.3 and later.

## Install

From the Asset Library:

1. In Godot, open the **AssetLib** tab and search for "soundza".
2. Click **Download**, then **Install**.
3. Open **Project › Project Settings › Plugins** and tick **Enabled** next to soundza.

From a release:

1. Download `soundza-godot-<version>.zip` from
   [Releases](https://github.com/soundza/soundza-godot/releases).
2. Unzip it in your project's folder. You should end up with `addons/soundza/`.
3. Enable it in **Project › Project Settings › Plugins**.

Once the plugin is enabled, look for the soundza dock below the Inspector, or
the **Sounds** tab at the top of the editor next to 2D, 3D and Script.

## Do you need an account?

You can try the plugin without an account. Search and listen as much as you
like, add 3 sounds, and make one AI sound effect (with up to 3 takes) or one
music loop. When you add a 4th sound, the plugin asks you to sign up.

A free account includes 500 sounds, 250 AI sound effects, 15 music loops and 5
full tracks a week, and you can make variations of a sound. To sign up or sign
in, approve the request in your browser. The plugin then finishes adding the
sound you picked. Check how much you've used at soundza.com/developers/keys.

## Updates

When a new version is out, the Sounds tab shows an **Update** button. It
downloads the release zip from this repo, checks it against soundza's checksum
for that release, and replaces `addons/soundza/`. Nothing outside that folder
changes. If scripts changed, it asks you to restart the editor.

An update replaces the whole `addons/soundza/` folder, so keep your own changes
elsewhere. Your settings are stored outside it and survive updates.

## Privacy

The plugin sends these things to soundza:

- **Your searches and filters**, and which sounds you add.
- **Prompts** you type to generate a sound or music.
- **The plugin and Godot versions**, with every request. The plugin also
  uses them when the editor starts, to check for updates and notices.
- **A random install ID**, made the first time the plugin runs. We use it to
  count installs. It isn't linked to you until you sign in.
- **Your API key**, once you sign in.
- **When you sign in:** a label like "Godot plugin on <your computer's name>"
  and your project's name, shown on the sign-in page so you know what you're
  approving.
- **Feedback**, if you send it from the plugin.

Like any website, soundza sees your IP address. Guest limits are counted on a
hashed copy of it.

When the editor starts, the plugin checks for updates and notices. If your
project has soundza sounds in it, it also asks once a day for a list of sounds
taken down since its last check, and compares that list with your project on
your computer.

The plugin never sends your project's files, scenes or scripts, or the list of
sounds already in your project. It sends nothing else while you aren't using it.

Your API key is stored in Godot's Editor Settings on your computer, outside your
project, so it never ends up in your project files. Sound previews and downloads
come from storage links, and the plugin sends your key only to soundza, never to
those.

## License

The plugin's code is under the [MIT license](LICENSE).

The sounds are under the [Soundza Standard License](https://soundza.com/license).
They're free to use in personal and commercial projects, and you don't need to
credit anyone. Don't resell a sound, share it unmodified on its own, or use the
sounds to train AI models. A few sounds were made with AI and are labelled.

## Issues and feedback

Report a bug or ask for something in
[Issues](https://github.com/soundza/soundza-godot/issues), or with the feedback
button in the plugin.

This repo is a copy of the plugin's source, published with each release.
The plugin is developed elsewhere, so we can't merge pull requests made here.
Open an issue instead.
