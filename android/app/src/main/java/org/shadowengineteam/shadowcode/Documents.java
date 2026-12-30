package org.shadowengineteam.shadowcode;

import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.UriPermission;
import android.database.Cursor;
import android.net.Uri;
import android.provider.DocumentsContract;
import android.provider.DocumentsContract.Document;
import android.util.Base64;

import java.io.ByteArrayOutputStream;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.HashMap;
import java.util.Map;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * Files that other apps keep for themselves, like Termux. There is no real path for them, only what the file dialog allowed.
 * The editor gets a made up one: /saf/id/name/and/the/rest
 */
class Documents
{
	private static final String START = "/saf/";
	private static final String[] COLUMNS = {Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED};

	private final ContentResolver resolver;
	private final SharedPreferences saved;

	/**
	 * The documents of paths that were used before, finding one goes through every folder above it.
	 */
	private final Map<String, Uri> found = new HashMap<>();

	Documents(Context context)
	{
		resolver = context.getContentResolver();
		saved = context.getSharedPreferences("documents", Context.MODE_PRIVATE);
	}

	static boolean isPath(String path)
	{
		return path != null && path.startsWith(START);
	}

	/**
	 * @return The path for what was chosen.
	 */
	String add(Uri chosen, boolean isFolder, int flags) throws IOException
	{
		int access = flags & (Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
		try
		{
			resolver.takePersistableUriPermission(chosen, access);
		}
		catch (SecurityException exception)
		{
			// Some apps only allow it until the editor closes
		}

		Uri document = isFolder ? DocumentsContract.buildDocumentUriUsingTree(chosen, DocumentsContract.getTreeDocumentId(chosen)) : chosen;
		Entry entry = query(document);
		if (entry == null)
			throw new FileNotFoundException("The app with this folder doesn't answer");

		String id = Integer.toHexString(chosen.hashCode());
		saved.edit().putString(id, chosen.toString()).commit();

		return START + id + "/" + entry.name.replace('/', '_');
	}

	/**
	 * Whether it's still allowed.
	 */
	boolean canUse(String path)
	{
		String root = saved.getString(path.split("/")[2], null);
		for (UriPermission permission : resolver.getPersistedUriPermissions())
			if (permission.getUri().toString().equals(root))
				return true;

		return false;
	}

	/**
	 * The same requests that the app has for real files, see client/src/bridge/protocol.ts.
	 */
	JSONObject run(String method, JSONObject params, byte[] body) throws JSONException
	{
		try
		{
			try
			{
				return new JSONObject().put("result", answer(method, params, body));
			}
			catch (Problem problem)
			{
				throw problem;
			}
			catch (Exception exception)
			{
				// Something can have moved since the last time
				found.clear();

				return new JSONObject().put("result", answer(method, params, body));
			}
		}
		catch (Problem problem)
		{
			return fail(problem.code, problem.getMessage());
		}
		catch (Exception exception)
		{
			return fail("NoPermissions", "The other app doesn't allow it: " + exception.getMessage());
		}
	}

	private static JSONObject fail(String code, String message) throws JSONException
	{
		return new JSONObject().put("error", new JSONObject().put("code", code).put("message", message));
	}

	private Object answer(String method, JSONObject params, byte[] body) throws Exception
	{
		String path = params.getString("path");
		switch (method)
		{
			case "fs.stat":
			{
				Entry entry = require(path);

				return new JSONObject().put("type", entry.getType()).put("size", entry.size).put("mtime", entry.modified).put("readonly", false);
			}
			case "fs.readDir":
				return readDir(path);
			case "fs.readFile":
				return Base64.encodeToString(readFile(path), Base64.NO_WRAP);
			case "fs.writeFile":
				writeFile(path, params.getBoolean("create"), params.getBoolean("overwrite"), body);
				break;
			case "fs.createFolder":
				createFolder(path);
				break;
			case "fs.rename":
				rename(path, params.getString("newPath"), params.getBoolean("overwrite"));
				break;
			case "fs.delete":
				delete(path);
				break;
			default:
				throw new Problem("Internal", "Unknown request: " + method);
		}

		return JSONObject.NULL;
	}

	private JSONArray readDir(String path) throws Exception
	{
		if (!require(path).isFolder)
			throw new Problem("NotADirectory", "Not a folder: " + path);

		JSONArray entries = new JSONArray();
		Uri folder = find(path);
		try (Cursor cursor = list(folder))
		{
			while (cursor != null && cursor.moveToNext())
			{
				Entry entry = new Entry(cursor);
				found.put(path + "/" + entry.name, DocumentsContract.buildDocumentUriUsingTree(folder, entry.id));
				entries.put(new JSONObject().put("name", entry.name).put("type", entry.getType()));
			}
		}

		return entries;
	}

	private byte[] readFile(String path) throws Exception
	{
		if (require(path).isFolder)
			throw new Problem("IsADirectory", "Is a folder: " + path);

		try (InputStream input = resolver.openInputStream(find(path)))
		{
			ByteArrayOutputStream content = new ByteArrayOutputStream();
			byte[] buffer = new byte[65536];
			int length;
			while ((length = input.read(buffer)) > 0)
				content.write(buffer, 0, length);

			return content.toByteArray();
		}
	}

	private void writeFile(String path, boolean create, boolean overwrite, byte[] content) throws Exception
	{
		Uri file = find(path);
		if (file == null)
		{
			if (!create)
				throw new Problem("NotFound", "Not found: " + path);

			file = create(path, "application/octet-stream");
		}
		else if (query(file).isFolder)
			throw new Problem("IsADirectory", "Is a folder: " + path);
		else if (!overwrite)
			throw new Problem("Exists", "Already exists: " + path);

		try (OutputStream output = resolver.openOutputStream(file, "wt"))
		{
			output.write(content);
		}
	}

	private void createFolder(String path) throws Exception
	{
		if (find(path) != null)
		{
			if (!require(path).isFolder)
				throw new Problem("Exists", "Already exists: " + path);
			return;
		}

		createFolder(getParent(path));
		create(path, Document.MIME_TYPE_DIR);
	}

	private Uri create(String path, String type) throws Exception
	{
		Uri folder = find(getParent(path));
		if (folder == null)
			throw new Problem("NotFound", "Not found: " + getParent(path));

		Uri created = DocumentsContract.createDocument(resolver, folder, type, getName(path));
		if (created == null)
			throw new Problem("NoPermissions", "Could not create " + path);

		found.put(path, created);

		return created;
	}

	private void rename(String path, String newPath, boolean overwrite) throws Exception
	{
		require(path);
		if (!path.equalsIgnoreCase(newPath) && find(newPath) != null)
		{
			if (!overwrite)
				throw new Problem("Exists", "Already exists: " + newPath);
			delete(newPath);
		}

		Uri document = find(path);
		if (!getParent(path).equals(getParent(newPath)))
		{
			require(getParent(newPath));
			document = DocumentsContract.moveDocument(resolver, document, find(getParent(path)), find(getParent(newPath)));
		}
		if (document != null && !getName(path).equals(getName(newPath)))
			DocumentsContract.renameDocument(resolver, document, getName(newPath));
		found.clear();
	}

	private void delete(String path) throws Exception
	{
		// Only what's inside of the folder that was chosen
		if (path.split("/").length < 5)
			throw new Problem("NoPermissions", "Can't delete the open folder");

		require(path);
		DocumentsContract.deleteDocument(resolver, find(path));
		found.clear();
	}

	private Entry require(String path) throws Exception
	{
		Uri document = find(path);
		Entry entry = document == null ? null : query(document);
		if (entry == null)
		{
			found.clear();
			throw new Problem("NotFound", "Not found: " + path);
		}

		return entry;
	}

	/**
	 * @return Null when it doesn't exist.
	 */
	private Uri find(String path) throws Exception
	{
		Uri known = found.get(path);
		if (known != null)
			return known;

		String[] parts = path.split("/");
		String root = parts.length < 4 ? null : saved.getString(parts[2], null);
		if (root == null)
			throw new Problem("NotFound", "Not found: " + path);

		if (parts.length == 4)
		{
			Uri chosen = Uri.parse(root);

			return DocumentsContract.isTreeUri(chosen) ? DocumentsContract.buildDocumentUriUsingTree(chosen, DocumentsContract.getTreeDocumentId(chosen)) : chosen;
		}

		Uri folder = find(getParent(path));
		if (folder == null || !DocumentsContract.isTreeUri(folder))
			return null;

		String name = getName(path);
		try (Cursor cursor = list(folder))
		{
			while (cursor != null && cursor.moveToNext())
			{
				Entry entry = new Entry(cursor);
				if (!entry.name.equals(name))
					continue;

				Uri document = DocumentsContract.buildDocumentUriUsingTree(folder, entry.id);
				found.put(path, document);

				return document;
			}
		}

		return null;
	}

	private Cursor list(Uri folder)
	{
		return resolver.query(DocumentsContract.buildChildDocumentsUriUsingTree(folder, DocumentsContract.getDocumentId(folder)), COLUMNS, null, null, null);
	}

	private Entry query(Uri document)
	{
		try (Cursor cursor = resolver.query(document, COLUMNS, null, null, null))
		{
			return cursor != null && cursor.moveToFirst() ? new Entry(cursor) : null;
		}
	}

	private static String getParent(String path)
	{
		return path.substring(0, path.lastIndexOf('/'));
	}

	private static String getName(String path)
	{
		return path.substring(path.lastIndexOf('/') + 1);
	}

	/**
	 * Apps can leave out columns, or have them in another order.
	 */
	private static class Entry
	{
		final String id;
		final String name;
		final boolean isFolder;
		final long size;
		final long modified;

		Entry(Cursor cursor)
		{
			id = getText(cursor, Document.COLUMN_DOCUMENT_ID);
			String shown = getText(cursor, Document.COLUMN_DISPLAY_NAME);
			name = shown == null ? "files" : shown;
			isFolder = Document.MIME_TYPE_DIR.equals(getText(cursor, Document.COLUMN_MIME_TYPE));
			size = getNumber(cursor, Document.COLUMN_SIZE);
			modified = getNumber(cursor, Document.COLUMN_LAST_MODIFIED);
		}

		String getType()
		{
			return isFolder ? "directory" : "file";
		}

		private static String getText(Cursor cursor, String column)
		{
			int index = cursor.getColumnIndex(column);

			return index < 0 ? null : cursor.getString(index);
		}

		private static long getNumber(Cursor cursor, String column)
		{
			int index = cursor.getColumnIndex(column);

			return index < 0 || cursor.isNull(index) ? 0 : cursor.getLong(index);
		}
	}

	private static class Problem extends Exception
	{
		final String code;

		Problem(String code, String message)
		{
			super(message);
			this.code = code;
		}
	}
}
