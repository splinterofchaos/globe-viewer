# Globe

A political map of Earth, home to the majority of the world's population,
rendered to a globe for your viewing pleasure.

This works mostly like your normal map viewers. There's a search in the
upper-left where you can type country, state/province/etc, or city names to fly
over to that location. `Ctrl`+`f` puts the cursor in the search bar, or `/` for
certain editor users, and `Ctrl`+`v` or `+` is a shortcut to paste into search
from clipboard.

The application can be pinned so that it remains on top of other applications,
good for looking up locations while reading the news or articles about them.

## Controls

| Key | |
| --- | --- |
| `W` `A` `S` `D` or the arrow keys | move around the globe |
| `F11` | full screen |
| `/` or `Ctrl`+`F` | enter search box |
| `+` or `Ctrl`+`V` | paste the clipboard into the search box |
| Right click | leave the country that was entered |
| `Esc` | close the sources dialogue, else the settings, else leave the country that was entered, else quit |


## Building

First, download [Zig](https://ziglang.org) 0.16.

We depend on a few python libraries so please install Python and pip first,
then numpy and pillow with

    pip install numpy pillow

In order to run fast and deliver the highest quality image, the first build
creates a lot of artifacts that are read at runtime and can take a long time.

    zig build run

## Using a different map picture

The built-in map is drawn from vector data, but any image that covers the
whole world in the *equirectangular* projection (twice as wide as tall,
longitude and latitude evenly spaced, Greenwich in the middle) can be wrapped
around the globe instead:

```
zig build run -- --map path/to/map.jpg
```

or drop the image file onto the window. The picture replaces the country
colours and is remembered in the settings; Map (under Display) has a button
to go back to the built-in map, and a switch to put the borders on top of
the picture.

Maps drawn in other projections (Robinson, Equal Earth, Winkel Tripel: most
printed wall maps) have to be re-projected first or they will not line up.

## Credits

[SOURCES.md](SOURCES.md) is the full list: every data set, font, library
and published method the app depends on, with its author, licence, the
provenance of this project's copy and how it is used. The app embeds that
file and shows it, with the licence texts that must accompany the binary,
under Config, "Sources and licences".
