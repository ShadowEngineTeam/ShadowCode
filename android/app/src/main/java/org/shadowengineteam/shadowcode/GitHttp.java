package org.shadowengineteam.shadowcode;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Base64;

/**
 * The internet for Git, see native/git/GitHttpAndroid.cpp
 */
class GitHttp
{
	private static final int CONNECT_TIMEOUT = 15000;
	/**
	 * GitHub needs a while to pack big repositories.
	 */
	private static final int READ_TIMEOUT = 120000;

	/**
	 * Has to be called after the library was loaded.
	 */
	static native void prepare();

	/**
	 * @return Two bytes with the status, then what the site answered. The status is 0 when it wasn't reached.
	 */
	static byte[] request(String url, String type, byte[] body, String token)
	{
		HttpURLConnection connection = null;
		try
		{
			connection = (HttpURLConnection) new URL(url).openConnection();
			connection.setConnectTimeout(CONNECT_TIMEOUT);
			connection.setReadTimeout(READ_TIMEOUT);
			connection.setUseCaches(false);
			connection.setRequestProperty("User-Agent", "git/2.43.0 (Shadow Code)");
			if (!token.isEmpty())
				connection.setRequestProperty("Authorization", "Basic " + Base64.getEncoder().encodeToString(("x-access-token:" + token).getBytes(StandardCharsets.UTF_8)));
			if (!type.isEmpty())
			{
				connection.setDoOutput(true);
				connection.setFixedLengthStreamingMode(body.length);
				connection.setRequestProperty("Content-Type", type);
				try (OutputStream output = connection.getOutputStream())
				{
					output.write(body);
				}
			}

			int status = connection.getResponseCode();
			ByteArrayOutputStream answer = new ByteArrayOutputStream();
			answer.write(status >> 8);
			answer.write(status);
			if (status == HttpURLConnection.HTTP_OK)
			{
				try (InputStream input = connection.getInputStream())
				{
					byte[] buffer = new byte[65536];
					int length;
					while ((length = input.read(buffer)) > 0)
						answer.write(buffer, 0, length);
				}
			}

			return answer.toByteArray();
		}
		catch (IOException exception)
		{
			return new byte[2];
		}
		finally
		{
			if (connection != null)
				connection.disconnect();
		}
	}
}
