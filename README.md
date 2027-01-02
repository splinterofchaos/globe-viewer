# Globe

A political map of Earth, home to the majority of the world's population,
rendered to a globe for your viewing pleasure.

Notably, the code was all written by claude. I offered depressingly little
expertise to it.

My personal use-case is to pin the window so it stays on top while I read news
articles and search for countries, cities, and regions via `Ctrl+v` (or `+` for
vim users). I just found that google maps and earth didn't really provide an
interface that I found helpful.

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
