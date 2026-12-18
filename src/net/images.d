module net.images;

import core.time : days;
import std.algorithm : max, min;
import std.parallelism : task, TaskPool;
import std.stdio : stderr;
import std.typecons : Yes;

import cairo.c.functions : cairo_create, cairo_image_surface_create, cairo_image_surface_get_data, cairo_image_surface_get_stride, cairo_surface_destroy, cairo_surface_flush;
import cairo.c.types : cairo_format_t;
import cairo.context : Context;
import gdk.memory_texture : MemoryTexture;
import gdk.texture : Texture;
import gdk.types : MemoryFormat;
import gdkpixbuf.pixbuf : Pixbuf;
import gio.memory_input_stream : MemoryInputStream;
import glib.bytes : Bytes;
import glib.global : idleAdd;
import glib.types : PRIORITY_DEFAULT_IDLE;
import rsvg.handle : Handle;
import rsvg.types : Rectangle;

import net.cache : Cache;
import net.http : dataOf, Http;

struct Accent
{
	float red = 0.5;
	float green = 0.5;
	float blue = 0.5;
}

struct LoadedImage
{
	Texture texture;
	Accent accent;
}

alias ImageHandler = void delegate(LoadedImage image);

private struct Pixels
{
	int width;
	int height;
	size_t stride;
	MemoryFormat format;
	ubyte[] data;
	Accent accent;
}

final class Images
{
	/// Past this many pixel bytes the store drops the whole memory cache, and the images on screen load again from disk
	private enum size_t memoryLimit = 256 * Cache.megabyte;
	
	private static LoadedImage[string] decoded;
	private static size_t decodedBytes;
	private static TaskPool decoderPool;
	
	static void load(string url, int size, ImageHandler onImage)
	{
		import std.conv : to;
		
		string key = size.to!string ~ " " ~ url;
		
		if (auto image = key in decoded)
		{
			onImage(*image);
			
			return;
		}
		// A picture that fails keeps the placeholder that is already shown
		Http.fetchFirst(url, 7.days, (ubyte[] data) { decode(key, data, size, onImage); }, (string) {});
	}
	
	private static TaskPool decoders()
	{
		import std.parallelism : totalCPUs;
		
		if (decoderPool is null)
		{
			// The default taskPool has no worker on a machine with one core
			decoderPool = new TaskPool(max(totalCPUs - 1, 1));
			decoderPool.isDaemon = true;
		}
		
		return decoderPool;
	}
	
	private static void decode(string key, ubyte[] data, int size, ImageHandler onImage)
	{
		decoders.put(task({
			Pixels pixels;
			
			try
			{
				pixels = isVector(data) ? renderVector(data, size) : renderRaster(data, size);
				pixels.accent = accentOf(pixels);
			}
			catch (Exception error)
			{
				stderr.writeln("A picture could not be decoded: ", error.msg);
				
				return;
			}
			idleAdd(PRIORITY_DEFAULT_IDLE, () {
				show(key, pixels, onImage);
				
				return false;
			});
		}));
	}
	
	private static void show(string key, Pixels pixels, ImageHandler onImage)
	{
		auto texture = new MemoryTexture(pixels.width, pixels.height, pixels.format, new Bytes(pixels.data), pixels.stride);
		auto image = LoadedImage(texture, pixels.accent);
		
		if (decodedBytes + pixels.data.length > memoryLimit)
		{
			decoded = null;
			decodedBytes = 0;
		}
		decoded[key] = image;
		decodedBytes += pixels.data.length;
		onImage(image);
	}
	
	private static Accent accentOf(const ref Pixels pixels)
	{
		enum sampleStep = 3;
		bool isBgra = pixels.format == MemoryFormat.B8g8r8a8Premultiplied;
		size_t channels = pixels.format == MemoryFormat.R8g8b8 ? 3 : 4;
		double red = 0;
		double green = 0;
		double blue = 0;
		double weights = 0;
		
		for (int y = 0; y < pixels.height; y += sampleStep)
		{
			for (int x = 0; x < pixels.width; x += sampleStep)
			{
				auto pixel = pixels.data[y * pixels.stride + x * channels .. y * pixels.stride + (x + 1) * channels];
				double alpha = channels == 4 ? pixel[3] / 255.0 : 1.0;
				
				if (alpha <= 0)
				{
					continue;
				}
				
				double scale = isBgra ? 1.0 / (255.0 * alpha) : 1.0 / 255.0;
				double r = pixel[isBgra ? 2 : 0] * scale;
				double g = pixel[1] * scale;
				double b = pixel[isBgra ? 0 : 2] * scale;
				double saturation = max(r, g, b) - min(r, g, b);
				double weight = alpha * (0.05 + saturation * saturation);
				
				red += r * weight;
				green += g * weight;
				blue += b * weight;
				weights += weight;
			}
		}
		if (weights == 0)
		{
			return Accent.init;
		}
		
		return Accent(cast(float)(red / weights), cast(float)(green / weights), cast(float)(blue / weights));
	}
	
	/// Gzip data is an .svgz file
	private static bool isVector(const(ubyte)[] data)
	{
		import std.algorithm : canFind, startsWith;
		
		enum gzipMagic = [0x1f, 0x8b];
		
		return data.startsWith(gzipMagic) || (cast(const(char)[]) data[0 .. min($, 512)]).canFind("<svg");
	}
	
	private static Pixels renderRaster(ubyte[] data, int size)
	{
		auto pixbuf = Pixbuf.newFromStreamAtScale(MemoryInputStream.newFromBytes(new Bytes(data)), size, size, true);
		
		return Pixels(pixbuf.getWidth(), pixbuf.getHeight(), pixbuf.getRowstride(),
			pixbuf.getHasAlpha() ? MemoryFormat.R8g8b8a8 : MemoryFormat.R8g8b8, dataOf(pixbuf.readPixelBytes()));
	}
	
	/// Some systems have no pixbuf SVG loader
	private static Pixels renderVector(ubyte[] data, int size)
	{
		auto handle = Handle.newFromData(data);
		double width = size;
		double height = size;
		
		if (!handle.getIntrinsicSizeInPixels(width, height) || width <= 0 || height <= 0)
		{
			width = height = size;
		}
		
		double scale = size / max(width, height);
		int pixelWidth = max(cast(int)(width * scale + 0.5), 1);
		int pixelHeight = max(cast(int)(height * scale + 0.5), 1);
		
		auto surface = cairo_image_surface_create(cairo_format_t.Argb32, pixelWidth, pixelHeight);
		
		scope (exit)
		{
			cairo_surface_destroy(surface);
		}
		
		auto context = new Context(cairo_create(surface), Yes.Take);
		
		handle.renderDocument(context, Rectangle(0, 0, pixelWidth, pixelHeight));
		cairo_surface_flush(surface);
		
		int stride = cairo_image_surface_get_stride(surface);
		auto pixels = cairo_image_surface_get_data(surface)[0 .. stride * pixelHeight].dup;
		
		
		// Cairo's ARGB32 is B, G, R, A in memory on little-endian machines
		return Pixels(pixelWidth, pixelHeight, stride, MemoryFormat.B8g8r8a8Premultiplied, pixels);
	}
}
