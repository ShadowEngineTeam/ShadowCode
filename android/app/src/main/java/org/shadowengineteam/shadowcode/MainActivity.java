package org.shadowengineteam.shadowcode;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Insets;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.os.Handler;
import android.os.Looper;
import android.provider.DocumentsContract;
import android.provider.Settings;
import android.system.ErrnoException;
import android.system.Os;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import android.webkit.JavascriptInterface;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import org.haxe.HXCPP;
import org.json.JSONObject;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.Arrays;
import java.nio.charset.StandardCharsets;

/**
 * Starts Shadow Code, which is a local server here, and shows its page.
 */
public class MainActivity extends Activity
{
	private static final int CHECK_INTERVAL = 100;
	private static final int CHOOSE_FILES = 1;
	private static final int CHOOSE_FILE = 2;
	private static final int CHOOSE_FOLDER = 3;
	private static final long STACK_SIZE = 16 * 1024 * 1024;

	/**
	 * The project that runs in this process, it can only have one.
	 */
	private static String runningProject = null;

	private final Handler handler = new Handler(Looper.getMainLooper());
	private FrameLayout root;
	private View start;
	private TextView text;
	private WebView webView;
	private ValueCallback<Uri[]> chosenFiles;

	@Override
	protected void onCreate(Bundle state)
	{
		super.onCreate(state);

		text = new TextView(this);
		text.setGravity(Gravity.CENTER);
		text.setTextColor(Color.LTGRAY);
		text.setTextSize(16);
		int padding = (int) (24 * getResources().getDisplayMetrics().density);
		text.setPadding(padding, padding, padding, padding);

		root = new FrameLayout(this);
		root.setBackgroundColor(0xFF181818);
		root.addView(text);
		// Not behind the camera, the bars or the keyboard.
		root.setOnApplyWindowInsetsListener((view, insets) ->
		{
			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R)
			{
				Insets used = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
				view.setPadding(used.left, used.top, used.right, used.bottom);
			}
			else
			{
				view.setPadding(insets.getSystemWindowInsetLeft(), insets.getSystemWindowInsetTop(), insets.getSystemWindowInsetRight(), insets.getSystemWindowInsetBottom());
			}

			return insets;
		});
		setContentView(root);
		// Android 15 always does this
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R)
			getWindow().setDecorFitsSystemWindows(false);

		open(getIntent());
	}

	@Override
	protected void onNewIntent(Intent intent)
	{
		super.onNewIntent(intent);
		setIntent(intent);
		open(intent);
	}

	private void open(Intent intent)
	{
		SharedPreferences last = getSharedPreferences("last", MODE_PRIVATE);
		Uri address = intent.getData();
		if (address != null && address.getQueryParameter("project") != null)
			save(address.getQueryParameter("project"), address.getQueryParameter("mod"));
		// Opening another folder from the editor keeps the game
		if (address != null && address.getQueryParameter("game") != null)
			last.edit().putString("game", address.getQueryParameter("game")).putString("root", new File(address.getQueryParameter("project")).getParentFile().getParent()).commit();

		String project = last.getString("project", null);
		String mod = last.getString("mod", null);
		if (project == null)
		{
			showStart();
			return;
		}

		if (runningProject != null && !runningProject.equals(project))
		{
			// The editor keeps a backup of what isn't saved
			Intent restart = Intent.makeRestartActivityTask(getComponentName());
			restart.setPackage(getPackageName());
			startActivity(restart);
			Runtime.getRuntime().exit(0);
			return;
		}

		if (webView != null)
			return;

		if (!canUse(new File(project)))
		{
			askForStorage();
			return;
		}

		start(project, mod);
	}

	private void save(String project, String mod)
	{
		getSharedPreferences("last", MODE_PRIVATE).edit().putString("project", project).putString("mod", mod).commit();
	}

	/**
	 * Has the folders of mods and their code. It's the one of the game once that opened something, and our own without the game.
	 */
	private File getRoot()
	{
		String root = getSharedPreferences("last", MODE_PRIVATE).getString("root", null);

		return root == null ? getExternalFilesDir(null) : new File(root);
	}

	/**
	 * For when it's opened without the game.
	 */
	private void showStart()
	{
		LinearLayout list = new LinearLayout(this);
		list.setOrientation(LinearLayout.VERTICAL);
		text.setText("Shadow Code\n\nTo edit a mod of Shadow Engine, select it in the editors menu there and open Code Editor. Or start here:");
		hideStart();
		list.addView(text);
		addButton(list, "New Mod", this::askForName);
		addButton(list, "Open Folder", () -> startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), CHOOSE_FOLDER));

		File[] projects = new File(getRoot(), "projects").listFiles(File::isDirectory);
		if (projects != null)
		{
			Arrays.sort(projects);
			for (File project : projects)
				addButton(list, project.getName(), () -> openMod(project.getName()));
		}

		ScrollView scroll = new ScrollView(this);
		scroll.setFillViewport(true);
		list.setGravity(Gravity.CENTER);
		scroll.addView(list);
		root.addView(scroll);
		start = scroll;
	}

	private void hideStart()
	{
		((ViewGroup) text.getParent()).removeView(text);
		root.removeView(start);
		start = null;
	}

	private void addButton(LinearLayout list, String name, Runnable onTap)
	{
		Button button = new Button(this);
		button.setText(name);
		button.setAllCaps(false);
		button.setOnClickListener((view) -> onTap.run());
		list.addView(button, new LinearLayout.LayoutParams((int) (240 * getResources().getDisplayMetrics().density), LinearLayout.LayoutParams.WRAP_CONTENT));
	}

	private void askForName()
	{
		EditText name = new EditText(this);
		name.setSingleLine();
		new AlertDialog.Builder(this).setTitle("Name of the mod").setView(name).setNegativeButton("Cancel", null).setPositiveButton("Create", (dialog, button) ->
		{
			if (!openMod(name.getText().toString().trim()))
				Toast.makeText(this, "Mods can only have letters, numbers, spaces, - and _ in their name", Toast.LENGTH_LONG).show();
		}).show();
	}

	/**
	 * A new one gets an example.
	 *
	 * @return Whether the name can be used.
	 */
	private boolean openMod(String name)
	{
		if (!name.matches("[\\p{L}\\p{N}_-][\\p{L}\\p{N} ._-]*"))
			return false;

		save(new File(getRoot(), "projects/" + name).getPath(), new File(getRoot(), "mods/" + name).getPath());
		open(new Intent());

		return true;
	}

	/**
	 * Only the ones in projects are mods, the rest can only be edited.
	 */
	private void openFolder(File folder)
	{
		if (folder.getParentFile() != null && folder.getParentFile().equals(new File(getRoot(), "projects")))
		{
			openMod(folder.getName());
			return;
		}

		save(folder.getPath(), null);
		open(new Intent());
	}

	private static boolean canUse(File project)
	{
		return project.isDirectory() ? project.canWrite() : project.mkdirs();
	}

	/**
	 * Shadow Engine can have its files in the shared storage, that needs the same permission here.
	 */
	private void askForStorage()
	{
		// Only visible when there's no editor yet
		text.setText("Shadow Code can't use the files of Shadow Engine.\n\nAllow it to manage all files, then come back.");
		if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R)
		{
			if (checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED)
				requestPermissions(new String[] {Manifest.permission.WRITE_EXTERNAL_STORAGE}, 0);
			return;
		}

		if (Environment.isExternalStorageManager())
		{
			text.setText("Shadow Code can't use the files of Shadow Engine.\n\nBoth apps have to come from the same release.");
			return;
		}

		try
		{
			startActivity(new Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:" + getPackageName())));
		}
		catch (ActivityNotFoundException exception)
		{
			startActivity(new Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION));
		}
	}

	@Override
	protected void onRestart()
	{
		super.onRestart();
		if (webView == null && runningProject == null)
			open(getIntent());
	}

	@Override
	public void onRequestPermissionsResult(int code, String[] permissions, int[] results)
	{
		if (results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED)
			open(getIntent());
	}

	private void start(String project, String mod)
	{
		hideStart();
		root.addView(text);
		text.setText("Starting Shadow Code");
		File status = new File(getFilesDir(), "status");
		if (runningProject == null)
		{
			status.delete();
			try
			{
				File stubs = new File(getFilesDir(), "cppia.zip");
				copyStubs(stubs);
				Os.setenv("HOME", getFilesDir().getPath(), true);
				Os.setenv("TMPDIR", getCacheDir().getPath(), true);
				Os.setenv("SHADOW_CODE_STATUS", status.getPath(), true);
				Os.setenv("SHADOW_CODE_PROJECT", project, true);
				Os.setenv("SHADOW_CODE_MOD", mod == null ? "" : mod, true);
				Os.setenv("SHADOW_CODE_STUBS", stubs.getPath(), true);
			}
			catch (IOException | ErrnoException exception)
			{
				text.setText("Shadow Code could not start: " + exception.getMessage());
				return;
			}

			runningProject = project;
			new Thread(null, () ->
			{
				System.loadLibrary("ShadowCode");
				HXCPP.main();
			}, "Shadow Code", STACK_SIZE).start();
		}

		waitForStatus(status);
	}

	/**
	 * What mods are compiled with. Each version of the game has its own, so it's taken from the installed one. Ours is for when there's none.
	 */
	private void copyStubs(File target) throws IOException
	{
		String game = getSharedPreferences("last", MODE_PRIVATE).getString("game", null);
		try
		{
			copyAsset(game == null ? this : createPackageContext(game, 0), "cppia.zip", target);
		}
		catch (IOException | PackageManager.NameNotFoundException exception)
		{
			// The one from the last time still works when the game was removed
			if (!target.exists())
				copyAsset(this, "cppia.zip", target);
		}
	}

	private static void copyAsset(Context from, String name, File file) throws IOException
	{
		File copy = new File(file.getPath() + ".new");
		try (InputStream input = from.getAssets().open(name); OutputStream output = new FileOutputStream(copy))
		{
			byte[] buffer = new byte[65536];
			int length;
			while ((length = input.read(buffer)) > 0)
				output.write(buffer, 0, length);
		}

		if (!copy.renameTo(file))
			throw new IOException("Could not write " + file);
	}

	/**
	 * Shadow Code writes the address of the page there, or what went wrong.
	 */
	private void waitForStatus(File status)
	{
		String[] lines = read(status).split("\n", 2);
		if (lines.length < 2)
			handler.postDelayed(() -> waitForStatus(status), CHECK_INTERVAL);
		else if (lines[0].equals("url"))
			show(lines[1]);
		else
			text.setText(lines[1]);
	}

	private static String read(File file)
	{
		if (!file.exists())
			return "";

		try (FileInputStream input = new FileInputStream(file))
		{
			byte[] content = new byte[(int) file.length()];
			int length = input.read(content);

			return length < 0 ? "" : new String(content, 0, length, StandardCharsets.UTF_8);
		}
		catch (IOException exception)
		{
			return "";
		}
	}

	private void show(String address)
	{
		if (isDestroyed())
			return;

		webView = new WebView(this)
		{
			@Override
			public InputConnection onCreateInputConnection(EditorInfo info)
			{
				InputConnection connection = super.onCreateInputConnection(info);
				if (connection == null || (info.inputType & InputType.TYPE_MASK_CLASS) != InputType.TYPE_CLASS_TEXT)
					return connection;

				// Words aren't corrected, that would be wrong for code
				info.inputType |= InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS;

				return new CodeInputConnection(connection);
			}
		};
		webView.setBackgroundColor(0xFF1F1F1F);
		WebSettings settings = webView.getSettings();
		settings.setJavaScriptEnabled(true);
		settings.setDomStorageEnabled(true);
		webView.addJavascriptInterface(new PageInterface(), "shadowCodeApp");
		// Also for its confirm boxes
		webView.setWebChromeClient(new WebChromeClient()
		{
			@Override
			public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback, FileChooserParams params)
			{
				if (chosenFiles != null)
					chosenFiles.onReceiveValue(null);

				chosenFiles = callback;
				try
				{
					startActivityForResult(params.createIntent().putExtra(Intent.EXTRA_ALLOW_MULTIPLE, params.getMode() == FileChooserParams.MODE_OPEN_MULTIPLE), CHOOSE_FILES);
				}
				catch (ActivityNotFoundException exception)
				{
					chosenFiles = null;
					return false;
				}

				return true;
			}
		});
		webView.setWebViewClient(new WebViewClient()
		{
			@Override
			public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request)
			{
				if ("127.0.0.1".equals(request.getUrl().getHost()))
					return false;

				try
				{
					startActivity(new Intent(Intent.ACTION_VIEW, request.getUrl()));
				}
				catch (ActivityNotFoundException exception)
				{
					// Nothing can open it
				}

				return true;
			}
		});
		text.setVisibility(View.GONE);
		root.addView(webView, new FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT));
		webView.loadUrl(address);
	}

	@Override
	protected void onActivityResult(int request, int result, Intent data)
	{
		if (request == CHOOSE_FILE || request == CHOOSE_FOLDER)
		{
			sendChosen(result == RESULT_OK && data != null ? data.getData() : null, request == CHOOSE_FOLDER);
			return;
		}

		if (request != CHOOSE_FILES || chosenFiles == null)
			return;

		Uri[] files = null;
		if (result == RESULT_OK && data != null && data.getClipData() != null)
		{
			files = new Uri[data.getClipData().getItemCount()];
			for (int i = 0; i < files.length; i++)
				files[i] = data.getClipData().getItemAt(i).getUri();
		}
		else if (result == RESULT_OK && data != null && data.getData() != null)
		{
			files = new Uri[] {data.getData()};
		}

		chosenFiles.onReceiveValue(files);
		chosenFiles = null;
	}

	private void showBarColor(int color)
	{
		root.setBackgroundColor(color);
		// Newer versions show what's behind them
		getWindow().setStatusBarColor(color);
		getWindow().setNavigationBarColor(color);
		// Dark icons for bright themes
		getWindow().getDecorView().setSystemUiVisibility(Color.luminance(color) > 0.5 ? View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR : 0);
	}

	private void sendChosen(Uri document, boolean isFolder)
	{
		File file = document == null ? null : getFile(document, isFolder);
		if (document != null && file == null)
			Toast.makeText(this, "Only files on this device can be opened", Toast.LENGTH_LONG).show();
		if (file != null && !file.canRead())
		{
			askForStorage();
			Toast.makeText(this, "Allow Shadow Code to manage all files, then open it again", Toast.LENGTH_LONG).show();
			file = null;
		}

		if (webView == null)
		{
			if (file != null)
				openFolder(file);
			return;
		}

		webView.evaluateJavascript("window.shadowCodeChosen(" + (file == null ? "null" : JSONObject.quote(file.getPath())) + ")", null);
	}

	/**
	 * Haxe needs real files, not the documents that the dialog of Android gives.
	 *
	 * @return Null when it isn't one, like in a cloud.
	 */
	private static File getFile(Uri document, boolean isFolder)
	{
		String id = isFolder ? DocumentsContract.getTreeDocumentId(document) : DocumentsContract.getDocumentId(document);
		// The ones of Shadow Engine and others are the path already
		if (id.startsWith("/"))
			return new File(id);
		if (id.startsWith("raw:"))
			return new File(id.substring(4));
		if (id.equals("downloads"))
			return Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS);
		if (!"com.android.externalstorage.documents".equals(document.getAuthority()))
			return null;

		int end = id.indexOf(':');
		String storage = id.substring(0, end);
		String path = id.substring(end + 1);
		if (storage.equals("primary"))
			return new File(Environment.getExternalStorageDirectory(), path);
		if (storage.equals("home"))
			return new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS), path);

		return new File("/storage/" + storage, path);
	}

	/**
	 * Closes what's open in the editor first. Then it goes back to the game, closing the editor would lose where you were.
	 */
	@Override
	@SuppressWarnings("deprecation")
	public void onBackPressed()
	{
		if (webView == null)
		{
			moveTaskToBack(true);
			return;
		}

		webView.evaluateJavascript("window.shadowCodeBack ? window.shadowCodeBack() : false", (used) ->
		{
			if (!"true".equals(used))
				moveTaskToBack(true);
		});
	}

	/**
	 * What the page can use, see client/src/mobile/app.ts. It's only ever our own page.
	 */
	private class PageInterface
	{
		@JavascriptInterface
		public void setKeyboard(boolean visible)
		{
			handler.post(() ->
			{
				InputMethodManager keyboard = (InputMethodManager) getSystemService(INPUT_METHOD_SERVICE);
				if (visible)
				{
					webView.requestFocus();
					keyboard.showSoftInput(webView, 0);
				}
				else
				{
					keyboard.hideSoftInputFromWindow(webView.getWindowToken(), 0);
				}
			});
		}

		@JavascriptInterface
		public void setBarColor(String color)
		{
			handler.post(() -> showBarColor(Color.parseColor(color)));
		}

		@JavascriptInterface
		public void openProject(String project, String mod)
		{
			Uri address = new Uri.Builder().scheme("shadowcode").authority("open").appendQueryParameter("project", project).appendQueryParameter("mod", mod).build();
			handler.post(() -> open(new Intent(Intent.ACTION_VIEW, address)));
		}

		@JavascriptInterface
		public void openMod(String name)
		{
			handler.post(() -> MainActivity.this.openMod(name));
		}

		@JavascriptInterface
		public void choose(boolean folder)
		{
			Intent intent = new Intent(folder ? Intent.ACTION_OPEN_DOCUMENT_TREE : Intent.ACTION_OPEN_DOCUMENT);
			if (!folder)
				intent.addCategory(Intent.CATEGORY_OPENABLE).setType("*/*");
			handler.post(() -> startActivityForResult(intent, folder ? CHOOSE_FOLDER : CHOOSE_FILE));
		}

		@JavascriptInterface
		public String getClipboard()
		{
			ClipData clip = ((ClipboardManager) getSystemService(CLIPBOARD_SERVICE)).getPrimaryClip();

			return clip == null || clip.getItemCount() == 0 ? "" : clip.getItemAt(0).coerceToText(MainActivity.this).toString();
		}

		@JavascriptInterface
		public void setClipboard(String text)
		{
			((ClipboardManager) getSystemService(CLIPBOARD_SERVICE)).setPrimaryClip(ClipData.newPlainText("Shadow Code", text));
		}
	}
}
